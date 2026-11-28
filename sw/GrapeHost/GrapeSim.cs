// ==============================================================================
// sw/GrapeHost/GrapeSim.cs
//
// General-Purpose Windows XDMA Host & Long-Time N-Body Simulation Suite for
// XCKU5P Mini Collisionless 17-bit LNS GRAPE (64 pipes x 8-way VMP @ 300 MHz).
//
// Design & External Protocol (aligned with user's reference src.zip):
//   - CLI: --config FILE, --restart FILE, --override K=V[,K=V], --validate,
//          --dry-run, --verify, --benchmark N, --backend fpga|cpu, --help, --version
//   - Config: Standard INI ([simulation], [gravity], [ic], [output], [checkpoint],
//             [hardware], [log]) with IEEE CRC32 config_crc guard on restart.
//   - Binary Snapshot / Checkpoint (.bin): 160-byte Little-Endian header with
//     magic ("GRPSNAP1"/"GRPCHKP1"), endian marker 0x01020304, header & payload
//     IEEE CRC32, atomic write (.tmp -> flush -> replace), and checkpoint rotation.
//   - Diagnostics CSV (*_diag.csv): Full energy/momentum/Lagrangian radii PLUS
//     core-collapse (r01, r05, r_core, rho_core), two-component mass segregation
//     (r50_heavy/light, r10_heavy/light, f_heavy_core, T_heavy/light), negative
//     heat capacity (T_core, T_halo, E_core, Q_vir), and FPGA hardware telemetry.
//   - Run Manifest (*_meta.json): Machine-readable summary for pilot-production
//     report generation.
//   - Hardware Engine: Safe XDMA 2017.4 node access (\user, \h2c_0, \c2h_0),
//     automatic 65,536-particle J-chunking for arbitrary N (131K, 262K, 1M+),
//     and exact power-of-2 Henon-to-FPGA fixed-point/LNS mapping.
//
// Build (stock Windows .NET Framework 4.x, zero external dependencies):
//   powershell -ExecutionPolicy Bypass -File sw\GrapeHost\build_sim.ps1
// ==============================================================================
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;

namespace GrapeSim
{
    // ==========================================================================
    // 1. IEEE CRC32 (0xEDB88320, identical to src/core/mathutil.c)
    // ==========================================================================
    public static class Crc32
    {
        private static readonly uint[] Table = BuildTable();

        private static uint[] BuildTable()
        {
            uint[] t = new uint[256];
            for (uint i = 0; i < 256; i++)
            {
                uint c = i;
                for (int k = 0; k < 8; k++)
                    c = ((c & 1u) != 0) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
                t[i] = c;
            }
            return t;
        }

        public static uint Update(uint crc, byte[] data, int offset, int count)
        {
            uint c = ~crc;
            for (int i = 0; i < count; i++)
                c = Table[(c ^ data[offset + i]) & 0xFFu] ^ (c >> 8);
            return ~c;
        }

        public static uint Compute(byte[] data, int offset, int count)
        {
            return Update(0u, data, offset, count);
        }
    }

    // ==========================================================================
    // 2. Deterministic xoshiro256** RNG (serializable 4x uint64 state for restart)
    // ==========================================================================
    public sealed class Xoshiro256
    {
        public ulong[] S = new ulong[4];

        public Xoshiro256(ulong seed)
        {
            ulong z = seed;
            for (int i = 0; i < 4; i++)
            {
                z += 0x9E3779B97F4A7C15UL;
                ulong x = z;
                x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9UL;
                x = (x ^ (x >> 27)) * 0x94D049BB133111EBUL;
                S[i] = x ^ (x >> 31);
            }
        }

        private static ulong Rotl(ulong x, int k) { return (x << k) | (x >> (64 - k)); }

        public ulong NextU64()
        {
            ulong res = Rotl(S[1] * 5UL, 7) * 9UL;
            ulong t = S[1] << 17;
            S[2] ^= S[0]; S[3] ^= S[1]; S[1] ^= S[2]; S[0] ^= S[3];
            S[2] ^= t;
            S[3] = Rotl(S[3], 45);
            return res;
        }

        public double NextDouble()
        {
            return (NextU64() >> 11) * (1.0 / 9007199254740992.0);
        }
    }

    // ==========================================================================
    // 3. INI Config Parser (matches src/app/config.c)
    // ==========================================================================
    public sealed class IniConfig
    {
        private readonly Dictionary<string, string> _kv = new Dictionary<string, string>(StringComparer.Ordinal);

        public void Set(string key, string val) { _kv[key.Trim()] = val.Trim(); }

        public bool Load(string path)
        {
            if (!File.Exists(path)) return false;
            string section = "";
            foreach (string raw in File.ReadAllLines(path))
            {
                string line = raw.Trim();
                if (line.Length == 0 || line[0] == '#' || line[0] == ';') continue;
                if (line[0] == '[')
                {
                    int close = line.IndexOf(']');
                    if (close > 0) section = line.Substring(1, close - 1).Trim();
                    continue;
                }
                int eq = line.IndexOf('=');
                if (eq <= 0) continue;
                string k = line.Substring(0, eq).Trim();
                string v = line.Substring(eq + 1).Trim();
                for (int i = 0; i < v.Length; i++)
                {
                    if ((v[i] == ';' || v[i] == '#') && (i == 0 || char.IsWhiteSpace(v[i - 1])))
                    {
                        v = v.Substring(0, i).Trim();
                        break;
                    }
                }
                string full = (section.Length > 0) ? (section + "." + k) : k;
                _kv[full] = v;
            }
            return true;
        }

        public string Get(string key, string defVal)
        {
            string v;
            return _kv.TryGetValue(key, out v) ? v : defVal;
        }

        public double GetDouble(string key, double defVal)
        {
            string v;
            double r;
            if (_kv.TryGetValue(key, out v) &&
                double.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out r))
                return r;
            return defVal;
        }

        public long GetLong(string key, long defVal)
        {
            string v;
            if (!_kv.TryGetValue(key, out v)) return defVal;
            string low = v.ToLowerInvariant();
            if (low == "true" || low == "yes" || low == "on") return 1;
            if (low == "false" || low == "no" || low == "off") return 0;
            long r;
            return long.TryParse(v, NumberStyles.Integer, CultureInfo.InvariantCulture, out r) ? r : defVal;
        }

        public uint ComputeCrc(string[] keys)
        {
            uint h = 0;
            foreach (string k in keys)
            {
                string line = k + "=" + Get(k, "") + "\n";
                byte[] b = Encoding.UTF8.GetBytes(line);
                h = Crc32.Update(h, b, 0, b.Length);
            }
            return h;
        }
    }

    // ==========================================================================
    // 4. Particle System (SoA) + Binary Snapshot / Atomic Checkpoint I/O
    // ==========================================================================
    public sealed class ParticleSys
    {
        public int N;
        public double[] X, Y, Z;
        public double[] Vx, Vy, Vz;
        public double[] Ax, Ay, Az;
        public double[] Phi;
        public double[] Mass;
        public ulong[] Id;
        public byte[] Type; // 0 = light, 1 = heavy, 2 = escaper

        public ParticleSys(int n)
        {
            N = n;
            X = new double[n]; Y = new double[n]; Z = new double[n];
            Vx = new double[n]; Vy = new double[n]; Vz = new double[n];
            Ax = new double[n]; Ay = new double[n]; Az = new double[n];
            Phi = new double[n];
            Mass = new double[n];
            Id = new ulong[n];
            Type = new byte[n];
        }
    }

    public sealed class StateMeta
    {
        public const int HEADER_SIZE = 160;
        public const uint VERSION = 1;
        public const uint ENDIAN_MARK = 0x01020304u;
        public const uint FIELD_ACC = 1u;
        public const uint FIELD_POT = 2u;
        public const string MAGIC_SNAP = "GRPSNAP1";
        public const string MAGIC_CHKP = "GRPCHKP1";

        public string Magic = MAGIC_SNAP;
        public uint Flags;
        public uint ConfigCrc;
        public ulong Step;
        public double Time;
        public double Dt;
        public ulong N;
        public ulong WallMs;
        public double ETotal;
        public double[] L = new double[3];
        public ulong[] Rng = new ulong[4];
        public uint PipesVmp;
        public uint FreqMhz;
        public ulong TotalFpgaCycles;
    }

    public static class StateIO
    {
        private static long PayloadSize(int n, uint flags)
        {
            // x,y,z,vx,vy,vz (6*8) + mass (8) + id (8) + type (1) = 65 B/particle
            long b = (long)n * 65L;
            if ((flags & StateMeta.FIELD_ACC) != 0) b += (long)n * 24L;
            if ((flags & StateMeta.FIELD_POT) != 0) b += (long)n * 8L;
            return b;
        }

        private static uint CrcDoubles(uint crc, double[] arr)
        {
            byte[] buf = new byte[arr.Length * 8];
            Buffer.BlockCopy(arr, 0, buf, 0, buf.Length);
            return Crc32.Update(crc, buf, 0, buf.Length);
        }

        private static uint CrcUlongs(uint crc, ulong[] arr)
        {
            byte[] buf = new byte[arr.Length * 8];
            Buffer.BlockCopy(arr, 0, buf, 0, buf.Length);
            return Crc32.Update(crc, buf, 0, buf.Length);
        }

        private static void WriteDoubles(BinaryWriter bw, double[] arr)
        {
            byte[] buf = new byte[arr.Length * 8];
            Buffer.BlockCopy(arr, 0, buf, 0, buf.Length);
            bw.Write(buf);
        }

        private static void ReadDoubles(BinaryReader br, double[] arr)
        {
            byte[] buf = br.ReadBytes(arr.Length * 8);
            if (buf.Length != arr.Length * 8) throw new IOException("Short read on f64 array");
            Buffer.BlockCopy(buf, 0, arr, 0, buf.Length);
        }

        public static void WriteAtomic(string path, ParticleSys ps, StateMeta m)
        {
            string tmp = path + ".tmp";
            uint pcrc = 0;
            pcrc = CrcDoubles(pcrc, ps.X);
            pcrc = CrcDoubles(pcrc, ps.Y);
            pcrc = CrcDoubles(pcrc, ps.Z);
            pcrc = CrcDoubles(pcrc, ps.Vx);
            pcrc = CrcDoubles(pcrc, ps.Vy);
            pcrc = CrcDoubles(pcrc, ps.Vz);
            if ((m.Flags & StateMeta.FIELD_ACC) != 0)
            {
                pcrc = CrcDoubles(pcrc, ps.Ax);
                pcrc = CrcDoubles(pcrc, ps.Ay);
                pcrc = CrcDoubles(pcrc, ps.Az);
            }
            if ((m.Flags & StateMeta.FIELD_POT) != 0)
                pcrc = CrcDoubles(pcrc, ps.Phi);
            pcrc = CrcDoubles(pcrc, ps.Mass);
            pcrc = CrcUlongs(pcrc, ps.Id);
            pcrc = Crc32.Update(pcrc, ps.Type, 0, ps.Type.Length);

            long pbytes = PayloadSize(ps.N, m.Flags);
            byte[] h = new byte[StateMeta.HEADER_SIZE];
            byte[] mag = Encoding.ASCII.GetBytes(m.Magic.PadRight(8).Substring(0, 8));
            Buffer.BlockCopy(mag, 0, h, 0, 8);
            Buffer.BlockCopy(BitConverter.GetBytes(StateMeta.VERSION), 0, h, 8, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(StateMeta.ENDIAN_MARK), 0, h, 12, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(m.Flags), 0, h, 16, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(m.ConfigCrc), 0, h, 20, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(m.Step), 0, h, 24, 8);
            Buffer.BlockCopy(BitConverter.GetBytes(m.Time), 0, h, 32, 8);
            Buffer.BlockCopy(BitConverter.GetBytes(m.Dt), 0, h, 40, 8);
            Buffer.BlockCopy(BitConverter.GetBytes((ulong)ps.N), 0, h, 48, 8);
            Buffer.BlockCopy(BitConverter.GetBytes(m.WallMs), 0, h, 56, 8);
            Buffer.BlockCopy(BitConverter.GetBytes((ulong)pbytes), 0, h, 64, 8);
            Buffer.BlockCopy(BitConverter.GetBytes(m.ETotal), 0, h, 72, 8);
            Buffer.BlockCopy(BitConverter.GetBytes(m.L[0]), 0, h, 80, 8);
            Buffer.BlockCopy(BitConverter.GetBytes(m.L[1]), 0, h, 88, 8);
            Buffer.BlockCopy(BitConverter.GetBytes(m.L[2]), 0, h, 96, 8);
            for (int i = 0; i < 4; i++)
                Buffer.BlockCopy(BitConverter.GetBytes(m.Rng[i]), 0, h, 104 + 8 * i, 8);
            Buffer.BlockCopy(BitConverter.GetBytes(m.PipesVmp), 0, h, 136, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(m.FreqMhz), 0, h, 140, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(pcrc), 0, h, 144, 4);
            uint hcrc = Crc32.Compute(h, 0, 148);
            Buffer.BlockCopy(BitConverter.GetBytes(hcrc), 0, h, 148, 4);
            Buffer.BlockCopy(BitConverter.GetBytes(m.TotalFpgaCycles), 0, h, 152, 8);

            using (var fs = new FileStream(tmp, FileMode.Create, FileAccess.Write, FileShare.None, 65536))
            using (var bw = new BinaryWriter(fs))
            {
                bw.Write(h);
                WriteDoubles(bw, ps.X); WriteDoubles(bw, ps.Y); WriteDoubles(bw, ps.Z);
                WriteDoubles(bw, ps.Vx); WriteDoubles(bw, ps.Vy); WriteDoubles(bw, ps.Vz);
                if ((m.Flags & StateMeta.FIELD_ACC) != 0)
                {
                    WriteDoubles(bw, ps.Ax); WriteDoubles(bw, ps.Ay); WriteDoubles(bw, ps.Az);
                }
                if ((m.Flags & StateMeta.FIELD_POT) != 0)
                    WriteDoubles(bw, ps.Phi);
                WriteDoubles(bw, ps.Mass);
                byte[] idBuf = new byte[ps.N * 8];
                Buffer.BlockCopy(ps.Id, 0, idBuf, 0, idBuf.Length);
                bw.Write(idBuf);
                bw.Write(ps.Type);
                bw.Flush();
                fs.Flush(true);
            }

            if (File.Exists(path)) File.Delete(path);
            File.Move(tmp, path);
        }

        public static ParticleSys ReadState(string path, out StateMeta m)
        {
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 65536))
            using (var br = new BinaryReader(fs))
            {
                byte[] h = br.ReadBytes(StateMeta.HEADER_SIZE);
                if (h.Length != StateMeta.HEADER_SIZE) throw new IOException("Short header");
                if (BitConverter.ToUInt32(h, 12) != StateMeta.ENDIAN_MARK) throw new IOException("Endian mismatch");
                if (BitConverter.ToUInt32(h, 8) != StateMeta.VERSION) throw new IOException("Unsupported state version");
                uint storedHcrc = BitConverter.ToUInt32(h, 148);
                if (Crc32.Compute(h, 0, 148) != storedHcrc) throw new IOException("Header CRC32 mismatch");

                m = new StateMeta
                {
                    Magic = Encoding.ASCII.GetString(h, 0, 8),
                    Flags = BitConverter.ToUInt32(h, 16),
                    ConfigCrc = BitConverter.ToUInt32(h, 20),
                    Step = BitConverter.ToUInt64(h, 24),
                    Time = BitConverter.ToDouble(h, 32),
                    Dt = BitConverter.ToDouble(h, 40),
                    N = BitConverter.ToUInt64(h, 48),
                    WallMs = BitConverter.ToUInt64(h, 56),
                    ETotal = BitConverter.ToDouble(h, 72),
                    PipesVmp = BitConverter.ToUInt32(h, 136),
                    FreqMhz = BitConverter.ToUInt32(h, 140),
                    TotalFpgaCycles = BitConverter.ToUInt64(h, 152)
                };
                m.L[0] = BitConverter.ToDouble(h, 80);
                m.L[1] = BitConverter.ToDouble(h, 88);
                m.L[2] = BitConverter.ToDouble(h, 96);
                for (int i = 0; i < 4; i++) m.Rng[i] = BitConverter.ToUInt64(h, 104 + 8 * i);

                ulong pbytes = BitConverter.ToUInt64(h, 64);
                uint storedPcrc = BitConverter.ToUInt32(h, 144);
                int n = (int)m.N;
                if ((long)pbytes != PayloadSize(n, m.Flags)) throw new IOException("Payload size mismatch");

                // Stream CRC check
                uint pcrc = 0;
                byte[] chunk = new byte[65536];
                long left = (long)pbytes;
                while (left > 0)
                {
                    int want = (int)Math.Min(left, chunk.Length);
                    int got = fs.Read(chunk, 0, want);
                    if (got != want) throw new IOException("Short payload");
                    pcrc = Crc32.Update(pcrc, chunk, 0, got);
                    left -= got;
                }
                if (pcrc != storedPcrc) throw new IOException("Payload CRC32 mismatch");
                fs.Seek(StateMeta.HEADER_SIZE, SeekOrigin.Begin);

                var ps = new ParticleSys(n);
                ReadDoubles(br, ps.X); ReadDoubles(br, ps.Y); ReadDoubles(br, ps.Z);
                ReadDoubles(br, ps.Vx); ReadDoubles(br, ps.Vy); ReadDoubles(br, ps.Vz);
                if ((m.Flags & StateMeta.FIELD_ACC) != 0)
                {
                    ReadDoubles(br, ps.Ax); ReadDoubles(br, ps.Ay); ReadDoubles(br, ps.Az);
                }
                if ((m.Flags & StateMeta.FIELD_POT) != 0)
                    ReadDoubles(br, ps.Phi);
                ReadDoubles(br, ps.Mass);
                byte[] idBuf = br.ReadBytes(n * 8);
                Buffer.BlockCopy(idBuf, 0, ps.Id, 0, idBuf.Length);
                ps.Type = br.ReadBytes(n);
                return ps;
            }
        }

        public static void RotateCheckpoints(string dir, string prefix, int keep)
        {
            if (keep <= 0 || !Directory.Exists(dir)) return;
            string[] files = Directory.GetFiles(dir, prefix + "_chk_*.bin");
            if (files.Length <= keep) return;
            Array.Sort(files, StringComparer.Ordinal);
            for (int i = 0; i < files.Length - keep; i++)
            {
                try { File.Delete(files[i]); } catch { }
            }
        }
    }

    // ==========================================================================
    // 5. XCKU5P Mini XDMA 2017.4 Hardware Driver + J-Chunking Gravity Engine
    // ==========================================================================
    public sealed class GrapeFpga : IDisposable
    {
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern SafeFileHandle CreateFile(string name, uint access, uint share,
            IntPtr sa, uint disp, uint flags, IntPtr tmpl);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool SetFilePointerEx(SafeFileHandle h, long dist, out long newPos, uint method);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool ReadFile(SafeFileHandle h, byte[] buf, uint len, out uint rd, IntPtr ov);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool WriteFile(SafeFileHandle h, byte[] buf, uint len, out uint wr, IntPtr ov);

        [StructLayout(LayoutKind.Sequential)]
        struct SP_DEVICE_INTERFACE_DATA { public int cbSize; public Guid ClassGuid; public uint Flags; public IntPtr Rsv; }
        [DllImport("setupapi.dll", CharSet = CharSet.Unicode)]
        static extern IntPtr SetupDiGetClassDevs(ref Guid g, IntPtr e, IntPtr h, uint f);
        [DllImport("setupapi.dll", CharSet = CharSet.Unicode)]
        static extern bool SetupDiEnumDeviceInterfaces(IntPtr s, IntPtr d, ref Guid g, int i, ref SP_DEVICE_INTERFACE_DATA o);
        [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr s, ref SP_DEVICE_INTERFACE_DATA d, IntPtr b, int sz, out int req, IntPtr i);
        [DllImport("setupapi.dll")]
        static extern bool SetupDiDestroyDeviceInfoList(IntPtr s);

        static readonly Guid GUID_XDMA = new Guid("74c7e4a9-6d5d-4a70-bc0d-20691dff9e9d");
        public const int MAX_J_CHUNK = 65536; // On-chip UltraRAM JBUF_DEPTH

        SafeFileHandle _hUser, _hH2C, _hC2H;
        public uint Id { get; private set; }
        public uint Ver { get; private set; }
        public uint Status { get; private set; }
        public uint Pipes { get; private set; }
        public uint Vmp { get; private set; }
        public uint FreqMhz { get; private set; }
        public uint Profile { get; private set; }
        public double PeakGpps { get { return Pipes * FreqMhz * 1e-3; } }
        public double PeakGflops { get { return Pipes * FreqMhz * 0.038; } }
        public int BatchSize { get { return (int)(Pipes * Vmp); } }

        // Reusable DMA buffers to avoid GC churn during 40,000+ step runs
        private byte[] _iBuf = new byte[0];
        private byte[] _jBuf = new byte[0];
        private byte[] _oBuf = new byte[0];

        public static string FindBasePath()
        {
            Guid g = GUID_XDMA;
            IntPtr set = SetupDiGetClassDevs(ref g, IntPtr.Zero, IntPtr.Zero, 0x12);
            if (set == new IntPtr(-1)) return null;
            try
            {
                var d = new SP_DEVICE_INTERFACE_DATA();
                d.cbSize = Marshal.SizeOf(typeof(SP_DEVICE_INTERFACE_DATA));
                if (!SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref g, 0, ref d)) return null;
                int need;
                SetupDiGetDeviceInterfaceDetail(set, ref d, IntPtr.Zero, 0, out need, IntPtr.Zero);
                IntPtr p = Marshal.AllocHGlobal(need);
                try
                {
                    Marshal.WriteInt32(p, (IntPtr.Size == 8) ? 8 : 6);
                    if (!SetupDiGetDeviceInterfaceDetail(set, ref d, p, need, out need, IntPtr.Zero)) return null;
                    return Marshal.PtrToStringUni(new IntPtr(p.ToInt64() + 4));
                }
                finally { Marshal.FreeHGlobal(p); }
            }
            finally { SetupDiDestroyDeviceInfoList(set); }
        }

        public GrapeFpga()
        {
            string basePath = FindBasePath();
            if (basePath == null) throw new Exception("No XDMA device found.");
            // NEVER open bare basePath (XDMA 2017.4 BSOD 0x3B)
            _hUser = CreateFile(basePath + "\\user",  0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            _hH2C  = CreateFile(basePath + "\\h2c_0", 0x40000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            _hC2H  = CreateFile(basePath + "\\c2h_0", 0x80000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (_hUser.IsInvalid || _hH2C.IsInvalid || _hC2H.IsInvalid)
                throw new Exception("Failed to open XDMA nodes (check driver / warm reboot).");

            Id = ReadReg(0x00);
            Ver = ReadReg(0x04);
            Status = ReadReg(0x0C);
            uint cap = ReadReg(0x50);
            Pipes = cap & 0xFF;
            Vmp = (cap >> 8) & 0xFF;
            FreqMhz = (cap >> 16) & 0xFF;
            if (FreqMhz < 100) FreqMhz += 256; // 300 MHz wraps 8-bit CAP[23:16]
            Profile = (cap >> 24) & 0xFF;
        }

        public uint ReadReg(uint offset)
        {
            long pos; byte[] buf = new byte[4]; uint n;
            SetFilePointerEx(_hUser, offset, out pos, 0);
            ReadFile(_hUser, buf, 4, out n, IntPtr.Zero);
            return BitConverter.ToUInt32(buf, 0);
        }

        public void WriteReg(uint offset, uint val)
        {
            long pos; byte[] buf = BitConverter.GetBytes(val); uint n;
            SetFilePointerEx(_hUser, offset, out pos, 0);
            WriteFile(_hUser, buf, 4, out n, IntPtr.Zero);
        }

        public void WriteDdr(long addr, byte[] data, int len)
        {
            long pos; uint n;
            SetFilePointerEx(_hH2C, addr, out pos, 0);
            if (!WriteFile(_hH2C, data, (uint)len, out n, IntPtr.Zero) || n != (uint)len)
                throw new Exception("H2C DMA write failed at 0x" + addr.ToString("X"));
        }

        public void ReadDdr(long addr, byte[] data, int len)
        {
            long pos; uint n;
            SetFilePointerEx(_hC2H, addr, out pos, 0);
            if (!ReadFile(_hC2H, data, (uint)len, out n, IntPtr.Zero) || n != (uint)len)
                throw new Exception("C2H DMA read failed at 0x" + addr.ToString("X"));
        }

        private static ushort ComputeLastBatchXor16(byte[] obuf, int n, int batchSize)
        {
            int lastOff = ((n - 1) / batchSize) * batchSize;
            int s = lastOff * 32, e = n * 32;
            ushort acc = 0;
            for (int off = s; off < e; off += 2)
                acc ^= BitConverter.ToUInt16(obuf, off);
            return acc;
        }

        /// <summary>
        /// Compute gravitational accelerations (ax,ay,az) and potentials (phi) for all N particles
        /// on the XCKU5P Mini GRAPE FPGA using exact power-of-2 scaling and automatic J-chunking.
        ///   pos_scale = 2^26 (L_box = 64.0 Henon units; wraps cleanly at +/-32.0)
        ///   mass_scale = 2^52 (exact cancellation in a_phys = F_hw * 2^-scaleShift)
        /// </summary>
        public void ComputeGravity(ParticleSys ps, double eps, double boxLen, int scaleShift,
                                   bool verifyChecksum, out ulong totalCycles, out bool csumOk)
        {
            int N = ps.N;
            // Choose power-of-2 pos_scale = 2^posExp so boxLen = 2^(32 - posExp)
            // Default boxLen = 64.0 -> posExp = 26 -> massExp = 2 * posExp = 52
            int boxExp = (int)Math.Ceiling(Math.Log(Math.Max(boxLen, 16.0), 2.0));
            int posExp = 32 - boxExp;
            int massExp = 2 * posExp;
            double posScale = Math.Pow(2.0, posExp);
            double invAccScale = Math.Pow(2.0, -scaleShift);
            double invPotScale = Math.Pow(2.0, -(scaleShift + posExp));

            // Center coordinates around COM so particles stay far from +/-boxLen/2 wrap boundary
            double cx = 0, cy = 0, cz = 0, mt = 0;
            for (int i = 0; i < N; i++)
            {
                double m = ps.Mass[i];
                cx += m * ps.X[i]; cy += m * ps.Y[i]; cz += m * ps.Z[i]; mt += m;
            }
            if (mt > 0) { cx /= mt; cy /= mt; cz /= mt; }

            if (_iBuf.Length < N * 16) _iBuf = new byte[N * 16];
            if (_oBuf.Length < N * 32) _oBuf = new byte[N * 32];

            // Auto-select optimal scale_shift for arbitrary N (1K .. 1M+) when <= 0
            if (scaleShift <= 0)
            {
                int autoShift = 18 + (int)Math.Round(Math.Log(Math.Max(N, 1024) / 1024.0, 2.0));
                scaleShift = Math.Max(20, Math.Min(28, autoShift));
                invAccScale = Math.Pow(2.0, -scaleShift);
                invPotScale = Math.Pow(2.0, -(scaleShift + posExp));
            }

            double halfBox = Math.Pow(2.0, boxExp - 1) * 0.98;
            byte[] ib = _iBuf;
            Parallel.For(0, N, i =>
            {
                double dx = ps.X[i] - cx, dy = ps.Y[i] - cy, dz = ps.Z[i] - cz;
                if (dx > halfBox) dx = halfBox; else if (dx < -halfBox) dx = -halfBox;
                if (dy > halfBox) dy = halfBox; else if (dy < -halfBox) dy = -halfBox;
                if (dz > halfBox) dz = halfBox; else if (dz < -halfBox) dz = -halfBox;

                uint ix = unchecked((uint)(long)Math.Round(dx * posScale));
                uint iy = unchecked((uint)(long)Math.Round(dy * posScale));
                uint iz = unchecked((uint)(long)Math.Round(dz * posScale));
                double mLogD = (Math.Log(Math.Max(ps.Mass[i], 1e-30), 2.0) + massExp) * 256.0;
                ushort mLog = unchecked((ushort)(short)Math.Round(mLogD));

                int off = i * 16;
                ib[off + 0] = (byte)ix; ib[off + 1] = (byte)(ix >> 8); ib[off + 2] = (byte)(ix >> 16); ib[off + 3] = (byte)(ix >> 24);
                ib[off + 4] = (byte)iy; ib[off + 5] = (byte)(iy >> 8); ib[off + 6] = (byte)(iy >> 16); ib[off + 7] = (byte)(iy >> 24);
                ib[off + 8] = (byte)iz; ib[off + 9] = (byte)(iz >> 8); ib[off + 10] = (byte)(iz >> 16); ib[off + 11] = (byte)(iz >> 24);
                ib[off + 12] = (byte)mLog; ib[off + 13] = (byte)(mLog >> 8);
                ib[off + 14] = 0; ib[off + 15] = 0;
            });

            double epsInt = eps * posScale;
            double eps2LogD = Math.Log(Math.Max(epsInt * epsInt, 1.0), 2.0) * 256.0;
            uint eps2Log = 0x8000u | ((uint)Math.Round(eps2LogD) & 0x7FFFu);

            // DDR4 layout (1 GB DDR4 easily holds N up to several million):
            //   ddrJ = 0x00000000 (up to 65536 * 16B = 1 MB)
            //   ddrI = 0x01000000 (up to 16M * 16B = 256 MB)
            //   ddrO = 0x12000000 (up to 16M * 32B = 512 MB)
            uint ddrJ = 0x00000000u;
            uint ddrI = 0x01000000u;
            uint ddrO = 0x12000000u;

            // Upload all N i-particles once
            WriteDdr(ddrI, _iBuf, N * 16);

            Array.Clear(ps.Ax, 0, N);
            Array.Clear(ps.Ay, 0, N);
            Array.Clear(ps.Az, 0, N);
            Array.Clear(ps.Phi, 0, N);

            totalCycles = 0;
            csumOk = true;

            // Automatic J-chunking (handles N = 1 .. 1,000,000+)
            for (int jOff = 0; jOff < N; jOff += MAX_J_CHUNK)
            {
                int jCnt = Math.Min(MAX_J_CHUNK, N - jOff);
                int jBytes = jCnt * 16;
                if (jOff == 0 && jCnt == N)
                {
                    WriteDdr(ddrJ, _iBuf, jBytes);
                }
                else
                {
                    if (_jBuf.Length < jBytes) _jBuf = new byte[jBytes];
                    Buffer.BlockCopy(_iBuf, jOff * 16, _jBuf, 0, jBytes);
                    WriteDdr(ddrJ, _jBuf, jBytes);
                }

                WriteReg(0x24, (uint)N);
                WriteReg(0x28, (uint)jCnt);
                WriteReg(0x2C, ddrI);
                WriteReg(0x30, ddrJ);
                WriteReg(0x34, ddrO);
                WriteReg(0x38, eps2Log);
                WriteReg(0x3C, (uint)scaleShift);
                // 2-stage r_param_bad takes 2 cycles (6.7 ns); one dummy BAR0 read (~1 us) is plenty
                ReadReg(0x0C);

                WriteReg(0x20, 1u); // START
                for (;;)
                {
                    uint st = ReadReg(0x0C);
                    uint errCode = (st >> 8) & 0xFFu;
                    if (errCode != 0)
                        throw new Exception(string.Format("FPGA hardware error: STATUS=0x{0:X8} (err_code={1}, N_I={2}, N_J={3})",
                            st, errCode, N, jCnt));
                    if ((st & 1u) != 0) break;
                    Thread.SpinWait(50);
                }

                ulong cyc = ReadReg(0x48) | ((ulong)ReadReg(0x4C) << 32);
                totalCycles += cyc;
                uint hwCsum = ReadReg(0x44) & 0xFFFFu;

                ReadDdr(ddrO, _oBuf, N * 32);
                if (verifyChecksum)
                {
                    ushort hostCsum = ComputeLastBatchXor16(_oBuf, N, BatchSize);
                    if (hwCsum != hostCsum) csumOk = false;
                }

                byte[] ob = _oBuf;
                double ias = invAccScale, ips = invPotScale;
                Parallel.For(0, N, i =>
                {
                    int off = i * 32;
                    ps.Ax[i]  += BitConverter.ToInt64(ob, off + 0)  * ias;
                    ps.Ay[i]  += BitConverter.ToInt64(ob, off + 8)  * ias;
                    ps.Az[i]  += BitConverter.ToInt64(ob, off + 16) * ias;
                    ps.Phi[i] += BitConverter.ToInt64(ob, off + 24) * ips;
                });
            }
        }

        public void Dispose()
        {
            if (_hUser != null) _hUser.Dispose();
            if (_hH2C != null) _hH2C.Dispose();
            if (_hC2H != null) _hC2H.Dispose();
        }
    }

    // ==========================================================================
    // 6. CPU FP64 Reference Gravity (for --verify and --backend cpu)
    // ==========================================================================
    public static class CpuGravity
    {
        public static void Compute(ParticleSys ps, double eps)
        {
            int N = ps.N;
            double eps2 = eps * eps;
            Parallel.For(0, N, i =>
            {
                double xi = ps.X[i], yi = ps.Y[i], zi = ps.Z[i];
                double ax = 0, ay = 0, az = 0, phi = 0;
                for (int j = 0; j < N; j++)
                {
                    if (j == i) continue;
                    double dx = ps.X[j] - xi;
                    double dy = ps.Y[j] - yi;
                    double dz = ps.Z[j] - zi;
                    double r2 = dx * dx + dy * dy + dz * dz + eps2;
                    double invR = 1.0 / Math.Sqrt(r2);
                    double invR3 = invR / r2;
                    double mj = ps.Mass[j];
                    double f = mj * invR3;
                    ax += f * dx; ay += f * dy; az += f * dz;
                    phi -= mj * invR;
                }
                ps.Ax[i] = ax; ps.Ay[i] = ay; ps.Az[i] = az; ps.Phi[i] = phi;
            });
        }
    }

    // ==========================================================================
    // 7. Initial Conditions: Two-Component / Single-Mass Plummer Sphere (Henon)
    // ==========================================================================
    public static class InitialConditions
    {
        private static double PlummerQ(Xoshiro256 rng)
        {
            double pmax = (2.0 / 9.0) * Math.Pow(7.0 / 9.0, 3.5);
            for (;;)
            {
                double q = rng.NextDouble();
                double p = rng.NextDouble() * pmax;
                double q2 = q * q;
                if (p < q2 * Math.Pow(1.0 - q2, 3.5)) return q;
            }
        }

        public static ParticleSys GeneratePlummer(int N, double aPlummer, double heavyFrac,
                                                  double massRatio, double targetQ, double rCut,
                                                  Xoshiro256 rng)
        {
            var ps = new ParticleSys(N);
            int nHeavy = (heavyFrac > 0.0 && massRatio > 1.0) ? (int)Math.Round(N * heavyFrac) : 0;
            int nLight = N - nHeavy;
            double mLight = 1.0 / (nLight + nHeavy * massRatio);
            double mHeavy = mLight * massRatio;

            // Standard Henon Plummer scale: a = 3*pi/16 ≈ 0.5890486 for Rv = 1
            double a = (aPlummer > 0.0) ? aPlummer : (3.0 * Math.PI / 16.0);

            for (int i = 0; i < N; i++)
            {
                ps.Id[i] = (ulong)i;
                bool isHeavy = (i < nHeavy);
                ps.Type[i] = isHeavy ? (byte)1 : (byte)0;
                ps.Mass[i] = isHeavy ? mHeavy : mLight;

                double r;
                do
                {
                    double u = rng.NextDouble();
                    if (u < 1e-9) u = 1e-9;
                    r = a / Math.Sqrt(Math.Pow(u, -2.0 / 3.0) - 1.0);
                } while (rCut > 0.0 && r > rCut);

                double cosT = 2.0 * rng.NextDouble() - 1.0;
                double sinT = Math.Sqrt(Math.Max(0.0, 1.0 - cosT * cosT));
                double phi = 2.0 * Math.PI * rng.NextDouble();
                ps.X[i] = r * sinT * Math.Cos(phi);
                ps.Y[i] = r * sinT * Math.Sin(phi);
                ps.Z[i] = r * cosT;

                double vEsc = Math.Sqrt(2.0) * Math.Pow(r * r + a * a, -0.25);
                double v = PlummerQ(rng) * vEsc;
                double cosTv = 2.0 * rng.NextDouble() - 1.0;
                double sinTv = Math.Sqrt(Math.Max(0.0, 1.0 - cosTv * cosTv));
                double phiv = 2.0 * Math.PI * rng.NextDouble();
                ps.Vx[i] = v * sinTv * Math.Cos(phiv);
                ps.Vy[i] = v * sinTv * Math.Sin(phiv);
                ps.Vz[i] = v * cosTv;
            }

            // Shift to exact center of mass & zero net momentum
            double cx = 0, cy = 0, cz = 0, cvx = 0, cvy = 0, cvz = 0, mt = 0;
            for (int i = 0; i < N; i++)
            {
                double m = ps.Mass[i]; mt += m;
                cx += m * ps.X[i]; cy += m * ps.Y[i]; cz += m * ps.Z[i];
                cvx += m * ps.Vx[i]; cvy += m * ps.Vy[i]; cvz += m * ps.Vz[i];
            }
            for (int i = 0; i < N; i++)
            {
                ps.X[i] -= cx / mt; ps.Y[i] -= cy / mt; ps.Z[i] -= cz / mt;
                ps.Vx[i] -= cvx / mt; ps.Vy[i] -= cvy / mt; ps.Vz[i] -= cvz / mt;
            }

            // Rescale velocities to exact target virial ratio Q0 = 2K / |W|
            // (using analytical Plummer W = -3*pi/(32*a) as fast initial estimate,
            //  then refined after first exact FPGA/CPU potential pass)
            double K = 0;
            for (int i = 0; i < N; i++)
                K += 0.5 * ps.Mass[i] * (ps.Vx[i] * ps.Vx[i] + ps.Vy[i] * ps.Vy[i] + ps.Vz[i] * ps.Vz[i]);
            double Wapprox = -3.0 * Math.PI / (32.0 * a);
            if (K > 0 && targetQ > 0)
            {
                double vScale = Math.Sqrt((targetQ * Math.Abs(Wapprox)) / K);
                for (int i = 0; i < N; i++)
                {
                    ps.Vx[i] *= vScale; ps.Vy[i] *= vScale; ps.Vz[i] *= vScale;
                }
            }
            return ps;
        }

        public static void ExactVirialize(ParticleSys ps, double targetQ)
        {
            double K = 0, W = 0;
            for (int i = 0; i < ps.N; i++)
            {
                double m = ps.Mass[i];
                K += 0.5 * m * (ps.Vx[i] * ps.Vx[i] + ps.Vy[i] * ps.Vy[i] + ps.Vz[i] * ps.Vz[i]);
                W += 0.5 * m * ps.Phi[i];
            }
            if (K > 0 && W < 0 && targetQ > 0)
            {
                double vScale = Math.Sqrt((targetQ * Math.Abs(W)) / K);
                for (int i = 0; i < ps.N; i++)
                {
                    ps.Vx[i] *= vScale; ps.Vy[i] *= vScale; ps.Vz[i] *= vScale;
                }
            }
        }
    }

    // ==========================================================================
    // 8. Physics Diagnostics: Core Collapse, Mass Segregation, Negative Heat Cap.
    // ==========================================================================
    public sealed class DiagRecord
    {
        public double T;
        public ulong Step;
        public int N;
        public double K, Kint, Wself, E, Qvir;
        public double Lx, Ly, Lz;
        public double ComX, ComY, ComZ;
        public double RcX, RcY, RcZ; // Potential-weighted density center
        public double R01, R05, R10, R30, R50, R70, R90, Rcore, RhoCore;
        public int Ncore;
        public double R50Heavy, R50Light, R10Heavy, R10Light, FHeavyCore;
        public double THeavy, TLight;
        public double TCore, THalo, ECore;
        public double MTotal, MBound, MEsc, EDriftRel;
        public ulong FpgaCyclesStep;
        public double FpgaMsStep, FpgaGflopsStep, FpgaGppsStep;
        public int CsumOk;

        public static string CsvHeader()
        {
            return "t,step,N,K,Kint,Wself,E,Q_vir,Lx,Ly,Lz," +
                   "comx,comy,comz,rcx,rcy,rcz," +
                   "r01,r05,r10,r30,r50,r70,r90,r_core,rho_core,n_core," +
                   "r50_heavy,r50_light,r10_heavy,r10_light,f_heavy_core,T_heavy,T_light," +
                   "T_core,T_halo,E_core," +
                   "m_total,m_bound,m_esc,e_drift_rel," +
                   "fpga_cycles,fpga_ms,fpga_gflops,fpga_gpps,csum_ok";
        }

        public string ToCsvRow()
        {
            var ic = CultureInfo.InvariantCulture;
            return string.Format(ic,
                "{0:G8},{1},{2},{3:G10},{4:G10},{5:G10},{6:G10},{7:G6},{8:G10},{9:G10},{10:G10}," +
                "{11:G8},{12:G8},{13:G8},{14:G8},{15:G8},{16:G8}," +
                "{17:G8},{18:G8},{19:G8},{20:G8},{21:G8},{22:G8},{23:G8},{24:G8},{25:G8},{26}," +
                "{27:G8},{28:G8},{29:G8},{30:G8},{31:G6},{32:G8},{33:G8}," +
                "{34:G8},{35:G8},{36:G10}," +
                "{37:G8},{38:G8},{39:G8},{40:G6}," +
                "{41},{42:F3},{43:F2},{44:F2},{45}",
                T, Step, N, K, Kint, Wself, E, Qvir, Lx, Ly, Lz,
                ComX, ComY, ComZ, RcX, RcY, RcZ,
                R01, R05, R10, R30, R50, R70, R90, Rcore, RhoCore, Ncore,
                R50Heavy, R50Light, R10Heavy, R10Light, FHeavyCore, THeavy, TLight,
                TCore, THalo, ECore,
                MTotal, MBound, MEsc, EDriftRel,
                FpgaCyclesStep, FpgaMsStep, FpgaGflopsStep, FpgaGppsStep, CsumOk);
        }
    }

    public static class Diagnostics
    {
        private static double MassPercentile(double[] r, double[] m, int[] order, int count, double frac)
        {
            if (count == 0) return 0.0;
            double tot = 0;
            for (int k = 0; k < count; k++) tot += m[order[k]];
            double target = tot * frac;
            double acc = 0;
            for (int k = 0; k < count; k++)
            {
                acc += m[order[k]];
                if (acc >= target) return r[order[k]];
            }
            return r[order[count - 1]];
        }

        public static DiagRecord Measure(ParticleSys ps, double t, ulong step, double e0,
                                         ulong fpgaCycles, double fpgaMs, double fpgaGflops, bool csumOk)
        {
            int N = ps.N;
            var rec = new DiagRecord
            {
                T = t, Step = step, N = N,
                FpgaCyclesStep = fpgaCycles, FpgaMsStep = fpgaMs,
                FpgaGflopsStep = fpgaGflops, FpgaGppsStep = fpgaGflops / 38.0, CsumOk = csumOk ? 1 : 0
            };

            // 1. Center of mass & velocity
            double cx = 0, cy = 0, cz = 0, cvx = 0, cvy = 0, cvz = 0, mt = 0;
            for (int i = 0; i < N; i++)
            {
                double m = ps.Mass[i]; mt += m;
                cx += m * ps.X[i]; cy += m * ps.Y[i]; cz += m * ps.Z[i];
                cvx += m * ps.Vx[i]; cvy += m * ps.Vy[i]; cvz += m * ps.Vz[i];
            }
            if (mt > 0) { cx /= mt; cy /= mt; cz /= mt; cvx /= mt; cvy /= mt; cvz /= mt; }
            rec.ComX = cx; rec.ComY = cy; rec.ComZ = cz;

            // 2. Potential-weighted density center (robust core tracker: weight = (-phi)^4 * m)
            double wsum = 0, rcx = 0, rcy = 0, rcz = 0;
            double rcvx = 0, rcvy = 0, rcvz = 0;
            for (int i = 0; i < N; i++)
            {
                double p = Math.Max(0.0, -ps.Phi[i]);
                double p2 = p * p;
                double w = ps.Mass[i] * p2 * p2;
                wsum += w;
                rcx += w * ps.X[i]; rcy += w * ps.Y[i]; rcz += w * ps.Z[i];
                rcvx += w * ps.Vx[i]; rcvy += w * ps.Vy[i]; rcvz += w * ps.Vz[i];
            }
            if (wsum > 0)
            {
                rcx /= wsum; rcy /= wsum; rcz /= wsum;
                rcvx /= wsum; rcvy /= wsum; rcvz /= wsum;
            }
            else { rcx = cx; rcy = cy; rcz = cz; rcvx = cvx; rcvy = cvy; rcvz = cvz; }
            rec.RcX = rcx; rec.RcY = rcy; rec.RcZ = rcz;

            // 3. Global energies, angular momentum, bound/escaper, radii relative to density center
            double K = 0, Kint = 0, Wself = 0, Lx = 0, Ly = 0, Lz = 0;
            double mBound = 0, mEsc = 0;
            double[] rad = new double[N];
            int[] idxAll = new int[N];
            int nHeavy = 0, nLight = 0;
            double kHeavy = 0, kLight = 0;

            for (int i = 0; i < N; i++)
            {
                double m = ps.Mass[i];
                double vx = ps.Vx[i], vy = ps.Vy[i], vz = ps.Vz[i];
                double ux = vx - cvx, uy = vy - cvy, uz = vz - cvz;
                double v2 = vx * vx + vy * vy + vz * vz;
                double u2 = ux * ux + uy * uy + uz * uz;
                K += 0.5 * m * v2;
                Kint += 0.5 * m * u2;
                Wself += 0.5 * m * ps.Phi[i];
                Lx += m * (ps.Y[i] * vz - ps.Z[i] * vy);
                Ly += m * (ps.Z[i] * vx - ps.X[i] * vz);
                Lz += m * (ps.X[i] * vy - ps.Y[i] * vx);

                double eSpec = 0.5 * u2 + ps.Phi[i];
                if (eSpec < 0.0) mBound += m; else mEsc += m;

                double dx = ps.X[i] - rcx, dy = ps.Y[i] - rcy, dz = ps.Z[i] - rcz;
                rad[i] = Math.Sqrt(dx * dx + dy * dy + dz * dz);
                idxAll[i] = i;

                if (ps.Type[i] == 1) { nHeavy++; kHeavy += 0.5 * m * u2; }
                else { nLight++; kLight += 0.5 * m * u2; }
            }

            Array.Sort(idxAll, (a, b) => rad[a].CompareTo(rad[b]));

            rec.K = K; rec.Kint = Kint; rec.Wself = Wself;
            rec.E = K + Wself;
            rec.Qvir = (Wself < 0) ? (K / Math.Abs(Wself)) : 0.0;
            rec.Lx = Lx; rec.Ly = Ly; rec.Lz = Lz;
            rec.MTotal = mt; rec.MBound = mBound; rec.MEsc = mEsc;
            rec.EDriftRel = (e0 != 0.0) ? Math.Abs(rec.E - e0) / Math.Abs(e0) : 0.0;

            // 4. Mass-weighted Lagrangian radii
            rec.R01 = MassPercentile(rad, ps.Mass, idxAll, N, 0.01);
            rec.R05 = MassPercentile(rad, ps.Mass, idxAll, N, 0.05);
            rec.R10 = MassPercentile(rad, ps.Mass, idxAll, N, 0.10);
            rec.R30 = MassPercentile(rad, ps.Mass, idxAll, N, 0.30);
            rec.R50 = MassPercentile(rad, ps.Mass, idxAll, N, 0.50);
            rec.R70 = MassPercentile(rad, ps.Mass, idxAll, N, 0.70);
            rec.R90 = MassPercentile(rad, ps.Mass, idxAll, N, 0.90);

            // Density-weighted core radius (r_core = sqrt(sum(w_i r_i^2) / sum(w_i)))
            double wr2 = 0;
            for (int i = 0; i < N; i++)
            {
                double p = Math.Max(0.0, -ps.Phi[i]);
                double p2 = p * p;
                double w = ps.Mass[i] * p2 * p2;
                wr2 += w * rad[i] * rad[i];
            }
            rec.Rcore = (wsum > 0) ? Math.Sqrt(wr2 / wsum) : rec.R10;

            // 5. Core & Halo thermodynamics (Negative Heat Capacity diagnostics)
            //    Core = inner 10% mass (r <= r10); Halo = 30%..90% mass shell
            double mCore = 0, kCore = 0, wCore = 0, mHeavyInCore = 0;
            double mHalo = 0, kHalo = 0;
            int nCore = 0;
            double rCoreVol = Math.Max(rec.Rcore, 1e-6);
            double mInsideRc = 0;

            for (int i = 0; i < N; i++)
            {
                double m = ps.Mass[i];
                double ux = ps.Vx[i] - rcvx, uy = ps.Vy[i] - rcvy, uz = ps.Vz[i] - rcvz;
                double u2 = ux * ux + uy * uy + uz * uz;
                double ri = rad[i];
                if (ri <= rec.Rcore) { nCore++; mInsideRc += m; }
                if (ri <= rec.R10)
                {
                    mCore += m;
                    kCore += 0.5 * m * u2;
                    wCore += 0.5 * m * ps.Phi[i];
                    if (ps.Type[i] == 1) mHeavyInCore += m;
                }
                else if (ri >= rec.R30 && ri <= rec.R90)
                {
                    mHalo += m;
                    kHalo += 0.5 * m * u2;
                }
            }

            rec.Ncore = nCore;
            rec.RhoCore = mInsideRc / ((4.0 / 3.0) * Math.PI * rCoreVol * rCoreVol * rCoreVol);
            rec.FHeavyCore = (mCore > 0) ? (mHeavyInCore / mCore) : 0.0;
            // Specific kinetic temperature T = (2/3) * K / M = <v^2>/3
            rec.TCore = (mCore > 0) ? ((2.0 / 3.0) * kCore / mCore) : 0.0;
            rec.THalo = (mHalo > 0) ? ((2.0 / 3.0) * kHalo / mHalo) : 0.0;
            rec.ECore = kCore + wCore;

            // 6. Two-component species Lagrangian radii & kinetic temperatures
            rec.THeavy = (nHeavy > 0) ? (kHeavy / nHeavy) : 0.0;
            rec.TLight = (nLight > 0) ? (kLight / nLight) : 0.0;

            if (nHeavy > 0 && nLight > 0)
            {
                int[] idxH = new int[nHeavy], idxL = new int[nLight];
                int ih = 0, il = 0;
                for (int k = 0; k < N; k++)
                {
                    int id = idxAll[k];
                    if (ps.Type[id] == 1) idxH[ih++] = id;
                    else idxL[il++] = id;
                }
                rec.R10Heavy = MassPercentile(rad, ps.Mass, idxH, nHeavy, 0.10);
                rec.R50Heavy = MassPercentile(rad, ps.Mass, idxH, nHeavy, 0.50);
                rec.R10Light = MassPercentile(rad, ps.Mass, idxL, nLight, 0.10);
                rec.R50Light = MassPercentile(rad, ps.Mass, idxL, nLight, 0.50);
            }
            else
            {
                rec.R10Heavy = rec.R10; rec.R50Heavy = rec.R50;
                rec.R10Light = rec.R10; rec.R50Light = rec.R50;
            }

            return rec;
        }
    }

    // ==========================================================================
    // 9. Main Application & CLI Controller
    // ==========================================================================
    class Program
    {
        private const string VERSION_STR = "GrapeSim v1.0 (XCKU5P Mini 64x8 LNS GRAPE Host)";
        private static volatile bool _stopRequested = false;

        private static readonly string[] PHYS_KEYS = new[]
        {
            "simulation.N", "simulation.dt", "gravity.softening", "gravity.box_len",
            "gravity.scale_shift", "ic.type", "ic.plummer_a", "ic.heavy_frac",
            "ic.mass_ratio", "ic.target_q", "ic.r_cut"
        };

        static void PrintUsage()
        {
            Console.WriteLine(
                VERSION_STR + "\n" +
                "Usage: GrapeSim.exe [options]\n\n" +
                "Simulation mode (compatible with reference nbody CLI):\n" +
                "  --config FILE            read INI configuration\n" +
                "  --restart FILE           resume from atomic binary checkpoint (.bin)\n" +
                "  --override K=V[,K=V]     override INI values (repeatable)\n" +
                "  --backend fpga|cpu       gravity engine (default: fpga)\n" +
                "  --validate               validate config, print config_crc & exit\n" +
                "  --dry-run                generate IC, run 1 force step + diag & exit\n\n" +
                "Hardware bring-up & benchmark mode:\n" +
                "  --verify                 on-silicon Plummer N=2048 FP64 accuracy check\n" +
                "  --benchmark N            pure speed test for arbitrary N (J-chunked)\n" +
                "  --help / --version       show help or version");
        }

        static void RunPlummerVerify(GrapeFpga fpga)
        {
            int N = 2048;
            double eps = 0.02;
            Console.WriteLine("\n=== On-Silicon Plummer Sphere FP64 Accuracy Check (N={0}, eps={1}) ===", N, eps);
            var rng = new Xoshiro256(20261125UL);
            var psFpga = InitialConditions.GeneratePlummer(N, 0.0, 0.1, 5.0, 0.5, 16.0, rng);
            var psCpu = new ParticleSys(N);
            Array.Copy(psFpga.X, psCpu.X, N); Array.Copy(psFpga.Y, psCpu.Y, N); Array.Copy(psFpga.Z, psCpu.Z, N);
            Array.Copy(psFpga.Mass, psCpu.Mass, N);

            ulong cyc; bool csumOk;
            var sw = Stopwatch.StartNew();
            fpga.ComputeGravity(psFpga, eps, 64.0, 20, true, out cyc, out csumOk);
            sw.Stop();
            CpuGravity.Compute(psCpu, eps);

            double sumEF2 = 0, sumRF2 = 0, sumEP2 = 0, sumRP2 = 0, maxRel = 0;
            for (int i = 0; i < N; i++)
            {
                double dx = psFpga.Ax[i] - psCpu.Ax[i];
                double dy = psFpga.Ay[i] - psCpu.Ay[i];
                double dz = psFpga.Az[i] - psCpu.Az[i];
                double e2 = dx * dx + dy * dy + dz * dz;
                double r2 = psCpu.Ax[i] * psCpu.Ax[i] + psCpu.Ay[i] * psCpu.Ay[i] + psCpu.Az[i] * psCpu.Az[i];
                sumEF2 += e2; sumRF2 += r2;
                if (r2 > 0) { double rel = Math.Sqrt(e2 / r2); if (rel > maxRel) maxRel = rel; }
                double dp = psFpga.Phi[i] - psCpu.Phi[i];
                sumEP2 += dp * dp; sumRP2 += psCpu.Phi[i] * psCpu.Phi[i];
            }
            double rmsF = 100.0 * Math.Sqrt(sumEF2 / sumRF2);
            double rmsP = 100.0 * Math.Sqrt(sumEP2 / sumRP2);
            Console.WriteLine("  Sample[0] FPGA : Ax={0:E5} Ay={1:E5} Az={2:E5} Phi={3:E5}",
                psFpga.Ax[0], psFpga.Ay[0], psFpga.Az[0], psFpga.Phi[0]);
            Console.WriteLine("  Sample[0] FP64 : Ax={0:E5} Ay={1:E5} Az={2:E5} Phi={3:E5}",
                psCpu.Ax[0], psCpu.Ay[0], psCpu.Az[0], psCpu.Phi[0]);
            Console.WriteLine("  DMA Checksum   : {0}", csumOk ? "EXACT MATCH" : "MISMATCH!");
            Console.WriteLine("  Force RMS err  : {0:F4}% (max={1:F4}%, GRAPE-5 spec <= 0.35%)", rmsF, 100.0 * maxRel);
            Console.WriteLine("  Pot   RMS err  : {0:F4}% | cycles={1} ({2:F3} ms @ {3} MHz)",
                rmsP, cyc, (cyc / (fpga.FreqMhz * 1e6)) * 1e3, fpga.FreqMhz);
            Console.WriteLine("  RESULT         : {0}", (csumOk && rmsF <= 0.35 && rmsP <= 0.35) ? "PASS" : "FAIL");
        }

        static void RunBenchmark(GrapeFpga fpga, int N)
        {
            Console.WriteLine("\n=== Direct N-Body Speed Benchmark (N={0}, J-chunks={1}) ===",
                N, (N + GrapeFpga.MAX_J_CHUNK - 1) / GrapeFpga.MAX_J_CHUNK);
            var rng = new Xoshiro256(42UL);
            var ps = InitialConditions.GeneratePlummer(N, 0.0, 0.0, 1.0, 0.5, 16.0, rng);
            ulong cyc; bool csumOk;
            var sw = Stopwatch.StartNew();
            fpga.ComputeGravity(ps, 0.02, 64.0, 0, true, out cyc, out csumOk);
            sw.Stop();
            double secHw = cyc / (fpga.FreqMhz * 1e6);
            double secWall = sw.Elapsed.TotalSeconds;
            double gppsHw = ((double)N * (double)N) / (secHw * 1e9);
            double gppsWall = ((double)N * (double)N) / (secWall * 1e9);
            double gflopsHw = 38.0 * gppsHw;
            double gflopsWall = 38.0 * gppsWall;
            Console.WriteLine("  DONE: cycles={0} ({1:F3} ms @ {2} MHz) | wall={3:F2} ms",
                cyc, secHw * 1e3, fpga.FreqMhz, secWall * 1e3);
            Console.WriteLine("  PERF: sustained={0:F2} Gpps / {1:F1} GFLOPS (wall={2:F2} Gpps / {3:F1} GFLOPS, eff={4:F1}%) | csum={5}",
                gppsHw, gflopsHw, gppsWall, gflopsWall, 100.0 * gflopsHw / fpga.PeakGflops, csumOk ? "MATCH" : "MISMATCH");
        }

        static void WriteManifestJson(string path, IniConfig cfg, GrapeFpga fpga, string backend,
                                      int N, ulong steps, double tEnd, double wallSec,
                                      ulong totalFpgaCycles, long csumPass, long csumFail,
                                      DiagRecord firstRec, DiagRecord lastRec, string prefix)
        {
            var ic = CultureInfo.InvariantCulture;
            double fpgaSec = (fpga != null) ? (totalFpgaCycles / (fpga.FreqMhz * 1e6)) : 0.0;
            double sustainedGflops = (fpgaSec > 0) ? (38.0 * (double)N * (double)N * (steps + 1) / (fpgaSec * 1e9)) : 0.0;
            var sb = new StringBuilder();
            sb.AppendLine("{");
            sb.AppendFormat(ic, "  \"software\": \"{0}\",\n", VERSION_STR);
            sb.AppendFormat(ic, "  \"timestamp_utc\": \"{0:O}\",\n", DateTime.UtcNow);
            sb.AppendFormat(ic, "  \"backend\": \"{0}\",\n", backend);
            if (fpga != null)
            {
                sb.AppendFormat(ic, "  \"fpga_id\": \"0x{0:X8}\",\n", fpga.Id);
                sb.AppendFormat(ic, "  \"fpga_pipes\": {0},\n", fpga.Pipes);
                sb.AppendFormat(ic, "  \"fpga_vmp\": {0},\n", fpga.Vmp);
                sb.AppendFormat(ic, "  \"fpga_freq_mhz\": {0},\n", fpga.FreqMhz);
                sb.AppendFormat(ic, "  \"fpga_peak_gpps\": {0:F2},\n", fpga.PeakGpps);
                sb.AppendFormat(ic, "  \"fpga_peak_gflops\": {0:F2},\n", fpga.PeakGflops);
            }
            sb.AppendFormat(ic, "  \"simulation_name\": \"{0}\",\n", cfg.Get("simulation.name", prefix));
            sb.AppendFormat(ic, "  \"N\": {0},\n", N);
            sb.AppendFormat(ic, "  \"steps\": {0},\n", steps);
            sb.AppendFormat(ic, "  \"t_end\": {0:G8},\n", tEnd);
            sb.AppendFormat(ic, "  \"dt\": {0:G8},\n", cfg.GetDouble("simulation.dt", 0.005));
            sb.AppendFormat(ic, "  \"softening\": {0:G8},\n", cfg.GetDouble("gravity.softening", 0.015));
            sb.AppendFormat(ic, "  \"heavy_frac\": {0:G6},\n", cfg.GetDouble("ic.heavy_frac", 0.10));
            sb.AppendFormat(ic, "  \"mass_ratio\": {0:G6},\n", cfg.GetDouble("ic.mass_ratio", 5.0));
            sb.AppendFormat(ic, "  \"target_q0\": {0:G6},\n", cfg.GetDouble("ic.target_q", 0.35));
            sb.AppendFormat(ic, "  \"wall_seconds\": {0:F3},\n", wallSec);
            sb.AppendFormat(ic, "  \"total_fpga_cycles\": {0},\n", totalFpgaCycles);
            sb.AppendFormat(ic, "  \"total_interactions\": {0:E6},\n", (double)N * N * (steps + 1));
            sb.AppendFormat(ic, "  \"fpga_sustained_gpps\": {0:F2},\n", sustainedGflops / 38.0);
            sb.AppendFormat(ic, "  \"fpga_sustained_gflops\": {0:F2},\n", sustainedGflops);
            sb.AppendFormat(ic, "  \"dma_checksum_pass\": {0},\n", csumPass);
            sb.AppendFormat(ic, "  \"dma_checksum_fail\": {0},\n", csumFail);
            sb.AppendFormat(ic, "  \"initial_E\": {0:G10},\n", firstRec.E);
            sb.AppendFormat(ic, "  \"final_E\": {0:G10},\n", lastRec.E);
            sb.AppendFormat(ic, "  \"final_e_drift_rel\": {0:G6},\n", lastRec.EDriftRel);
            sb.AppendFormat(ic, "  \"initial_r_core\": {0:G6},\n", firstRec.Rcore);
            sb.AppendFormat(ic, "  \"final_r_core\": {0:G6},\n", lastRec.Rcore);
            sb.AppendFormat(ic, "  \"initial_f_heavy_core\": {0:G6},\n", firstRec.FHeavyCore);
            sb.AppendFormat(ic, "  \"final_f_heavy_core\": {0:G6},\n", lastRec.FHeavyCore);
            sb.AppendFormat(ic, "  \"initial_T_core\": {0:G6},\n", firstRec.TCore);
            sb.AppendFormat(ic, "  \"final_T_core\": {0:G6},\n", lastRec.TCore);
            sb.AppendFormat(ic, "  \"diag_csv\": \"{0}_diag.csv\"\n", prefix);
            sb.AppendLine("}");
            File.WriteAllText(path, sb.ToString(), Encoding.UTF8);
        }

        static int Main(string[] args)
        {
            string configPath = null, restartPath = null, backend = "fpga";
            bool validateOnly = false, dryRun = false, doVerify = false;
            int benchN = 0;
            var overrides = new List<string>();

            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if (a == "--help" || a == "-h") { PrintUsage(); return 0; }
                else if (a == "--version") { Console.WriteLine(VERSION_STR); return 0; }
                else if (a == "--config" && i + 1 < args.Length) configPath = args[++i];
                else if (a == "--restart" && i + 1 < args.Length) restartPath = args[++i];
                else if (a == "--backend" && i + 1 < args.Length) backend = args[++i].ToLowerInvariant();
                else if (a == "--override" && i + 1 < args.Length)
                {
                    foreach (string kv in args[++i].Split(','))
                        if (kv.Length > 0) overrides.Add(kv);
                }
                else if (a == "--validate") validateOnly = true;
                else if (a == "--dry-run") dryRun = true;
                else if (a == "--verify") doVerify = true;
                else if (a == "--benchmark" && i + 1 < args.Length) benchN = int.Parse(args[++i]);
                else
                {
                    Console.Error.WriteLine("Unknown option: " + a);
                    PrintUsage();
                    return 2;
                }
            }

            if (doVerify || benchN > 0)
            {
                using (var fpga = new GrapeFpga())
                {
                    Console.WriteLine("{0}\nID=0x{1:X8} VER=0x{2:X8} STATUS=0x{3:X8}\nCAP: {4} pipes x {5}-way VMP @ {6} MHz (Profile {7}) -> Peak {8:F2} Gpps ({9:F1} GFLOPS)",
                        VERSION_STR, fpga.Id, fpga.Ver, fpga.Status, fpga.Pipes, fpga.Vmp, fpga.FreqMhz, fpga.Profile, fpga.PeakGpps, fpga.PeakGflops);
                    if (doVerify) RunPlummerVerify(fpga);
                    if (benchN > 0) RunBenchmark(fpga, benchN);
                }
                return 0;
            }

            var cfg = new IniConfig();
            if (configPath != null && !cfg.Load(configPath))
            {
                Console.Error.WriteLine("Cannot load config: " + configPath);
                return 3;
            }
            foreach (string ov in overrides)
            {
                int eq = ov.IndexOf('=');
                if (eq <= 0) { Console.Error.WriteLine("Bad override: " + ov); return 2; }
                cfg.Set(ov.Substring(0, eq), ov.Substring(eq + 1));
            }

            int N = (int)cfg.GetLong("simulation.N", 4096);
            ulong seed = (ulong)cfg.GetLong("simulation.seed", 20261125);
            double dt = cfg.GetDouble("simulation.dt", 0.005);
            double tEnd = cfg.GetDouble("simulation.t_end", 150.0);
            double eps = cfg.GetDouble("gravity.softening", 0.015);
            double boxLen = cfg.GetDouble("gravity.box_len", 64.0);
            int scaleShift = (int)cfg.GetLong("gravity.scale_shift", 0);
            double aPlum = cfg.GetDouble("ic.plummer_a", 0.0);
            double heavyFrac = cfg.GetDouble("ic.heavy_frac", 0.10);
            double massRatio = cfg.GetDouble("ic.mass_ratio", 5.0);
            double targetQ = cfg.GetDouble("ic.target_q", 0.35);
            double rCut = cfg.GetDouble("ic.r_cut", 12.0);
            string outDir = cfg.Get("output.dir", "out/collapse");
            string prefix = cfg.Get("output.prefix", "collapse");
            double diagEvery = cfg.GetDouble("output.diag_every", 0.5);
            double snapEvery = cfg.GetDouble("output.snapshot_every", 10.0);
            double chkEvery = cfg.GetDouble("checkpoint.every", 25.0);
            int chkKeep = (int)cfg.GetLong("checkpoint.keep", 3);
            int progressEvery = (int)cfg.GetLong("log.progress_every", 500);
            bool checkCsumEveryStep = cfg.GetLong("hardware.verify_checksum", 1) != 0;

            uint configCrc = cfg.ComputeCrc(PHYS_KEYS);
            if (validateOnly)
            {
                Console.WriteLine("config OK: N={0} dt={1} t_end={2} eps={3} heavy_frac={4} mass_ratio={5} Q0={6} backend={7} config_crc=0x{8:X8}",
                    N, dt, tEnd, eps, heavyFrac, massRatio, targetQ, backend, configCrc);
                return 0;
            }

            GrapeFpga fpgaDev = null;
            try
            {
                if (backend == "fpga")
                {
                    fpgaDev = new GrapeFpga();
                    Console.WriteLine("[HW] XCKU5P Mini GRAPE Ready: ID=0x{0:X8} {1} pipes x {2} VMP @ {3} MHz (Peak {4:F2} Gpps / {5:F1} GFLOPS)",
                        fpgaDev.Id, fpgaDev.Pipes, fpgaDev.Vmp, fpgaDev.FreqMhz, fpgaDev.PeakGpps, fpgaDev.PeakGflops);
                }

                ParticleSys ps;
                var rng = new Xoshiro256(seed);
                double t = 0.0;
                ulong step = 0;
                ulong totalFpgaCycles = 0;
                bool restarted = false;

                if (restartPath != null)
                {
                    StateMeta meta;
                    ps = StateIO.ReadState(restartPath, out meta);
                    if (meta.ConfigCrc != configCrc)
                        throw new Exception(string.Format("Config CRC mismatch on restart: file 0x{0:X8} vs current 0x{1:X8}",
                            meta.ConfigCrc, configCrc));
                    N = ps.N; t = meta.Time; step = meta.Step; dt = meta.Dt;
                    totalFpgaCycles = meta.TotalFpgaCycles;
                    Array.Copy(meta.Rng, rng.S, 4);
                    restarted = true;
                    Console.WriteLine("[RESTART] Resumed from {0}: t={1:F4} step={2} N={3}", restartPath, t, step, N);
                }
                else
                {
                    ps = InitialConditions.GeneratePlummer(N, aPlum, heavyFrac, massRatio, targetQ, rCut, rng);
                }

                long csumPass = 0, csumFail = 0;
                Func<ulong, Tuple<ulong, double, double, bool>> computeForce = (curStep) =>
                {
                    if (fpgaDev != null)
                    {
                        ulong cyc; bool ok;
                        fpgaDev.ComputeGravity(ps, eps, boxLen, scaleShift, checkCsumEveryStep, out cyc, out ok);
                        totalFpgaCycles += cyc;
                        if (ok) csumPass++; else csumFail++;
                        double ms = (cyc / (fpgaDev.FreqMhz * 1e6)) * 1e3;
                        double gf = (38.0 * (double)N * (double)N) / ((cyc / (fpgaDev.FreqMhz * 1e6)) * 1e9);
                        return Tuple.Create(cyc, ms, gf, ok);
                    }
                    else
                    {
                        var swCpu = Stopwatch.StartNew();
                        CpuGravity.Compute(ps, eps);
                        swCpu.Stop();
                        double ms = swCpu.Elapsed.TotalMilliseconds;
                        double gf = (38.0 * (double)N * (double)N) / (swCpu.Elapsed.TotalSeconds * 1e9);
                        return Tuple.Create(0UL, ms, gf, true);
                    }
                };

                // Initial force & exact virialization (for fresh run)
                var f0 = computeForce(step);
                if (!restarted && targetQ > 0.0)
                {
                    InitialConditions.ExactVirialize(ps, targetQ);
                }

                var firstRec = Diagnostics.Measure(ps, t, step, 0.0, f0.Item1, f0.Item2, f0.Item3, f0.Item4);
                double e0 = firstRec.E;
                var lastRec = firstRec;

                Console.WriteLine("[INIT] N={0} E0={1:F6} Q0={2:F3} r_core={3:F4} r50={4:F4} f_heavy_core={5:F3} T_core={6:F4}",
                    N, firstRec.E, firstRec.Qvir, firstRec.Rcore, firstRec.R50, firstRec.FHeavyCore, firstRec.TCore);
                if (dryRun) return 0;

                Directory.CreateDirectory(outDir);
                string diagPath = Path.Combine(outDir, prefix + "_diag.csv");
                using (var fdiag = new StreamWriter(diagPath, restarted, Encoding.UTF8))
                {
                    if (!restarted)
                    {
                        fdiag.WriteLine(DiagRecord.CsvHeader());
                        fdiag.WriteLine(firstRec.ToCsvRow());
                        fdiag.Flush();
                        // Save t=0 initial snapshot
                        var m0 = BuildMeta(StateMeta.MAGIC_SNAP, StateMeta.FIELD_ACC | StateMeta.FIELD_POT,
                            configCrc, step, t, dt, firstRec, rng, fpgaDev, totalFpgaCycles, 0);
                        StateIO.WriteAtomic(Path.Combine(outDir, string.Format("{0}_snap_{1:D10}.bin", prefix, step)), ps, m0);
                    }

                    Console.CancelKeyPress += (s, ev) => { ev.Cancel = true; _stopRequested = true; Console.WriteLine("\n[SIG] Graceful stop requested, saving checkpoint..."); };

                    double nextDiag = (diagEvery > 0) ? (t + diagEvery) : 1e300;
                    double nextSnap = (snapEvery > 0) ? (t + snapEvery) : 1e300;
                    double nextChk  = (chkEvery > 0)  ? (t + chkEvery)  : 1e300;
                    var swAll = Stopwatch.StartNew();

                    while (t < tEnd - 1e-12 && !_stopRequested)
                    {
                        double h = (t + dt > tEnd) ? (tEnd - t) : dt;
                        double halfH = 0.5 * h;

                        // Symplectic Drift-Kick-Drift Leapfrog (matches src/physics/integrator.c)
                        for (int i = 0; i < N; i++)
                        {
                            ps.X[i] += ps.Vx[i] * halfH;
                            ps.Y[i] += ps.Vy[i] * halfH;
                            ps.Z[i] += ps.Vz[i] * halfH;
                        }

                        var fStep = computeForce(step + 1);

                        for (int i = 0; i < N; i++)
                        {
                            ps.Vx[i] += ps.Ax[i] * h;
                            ps.Vy[i] += ps.Ay[i] * h;
                            ps.Vz[i] += ps.Az[i] * h;
                            ps.X[i]  += ps.Vx[i] * halfH;
                            ps.Y[i]  += ps.Vy[i] * halfH;
                            ps.Z[i]  += ps.Vz[i] * halfH;
                        }

                        t += h;
                        step++;

                        if (diagEvery > 0 && t >= nextDiag - 1e-12)
                        {
                            lastRec = Diagnostics.Measure(ps, t, step, e0, fStep.Item1, fStep.Item2, fStep.Item3, fStep.Item4);
                            fdiag.WriteLine(lastRec.ToCsvRow());
                            fdiag.Flush();
                            nextDiag += diagEvery;
                            if (nextDiag <= t) nextDiag = t + diagEvery;
                        }

                        if (snapEvery > 0 && t >= nextSnap - 1e-12)
                        {
                            var ms = BuildMeta(StateMeta.MAGIC_SNAP, StateMeta.FIELD_ACC | StateMeta.FIELD_POT,
                                configCrc, step, t, dt, lastRec, rng, fpgaDev, totalFpgaCycles, (ulong)swAll.ElapsedMilliseconds);
                            StateIO.WriteAtomic(Path.Combine(outDir, string.Format("{0}_snap_{1:D10}.bin", prefix, step)), ps, ms);
                            nextSnap += snapEvery;
                            if (nextSnap <= t) nextSnap = t + snapEvery;
                        }

                        if (chkEvery > 0 && t >= nextChk - 1e-12)
                        {
                            var mc = BuildMeta(StateMeta.MAGIC_CHKP, StateMeta.FIELD_ACC | StateMeta.FIELD_POT,
                                configCrc, step, t, dt, lastRec, rng, fpgaDev, totalFpgaCycles, (ulong)swAll.ElapsedMilliseconds);
                            string chkFile = Path.Combine(outDir, string.Format("{0}_chk_{1:D10}.bin", prefix, step));
                            StateIO.WriteAtomic(chkFile, ps, mc);
                            StateIO.RotateCheckpoints(outDir, prefix, chkKeep);
                            nextChk += chkEvery;
                            if (nextChk <= t) nextChk = t + chkEvery;
                        }

                        if (progressEvery > 0 && (step % (ulong)progressEvery) == 0)
                        {
                            Console.WriteLine("[PROG] t={0:F2}/{1:F1} ({2:F1}%) step={3} | r_core={4:F4} f_H={5:F3} T_c={6:F3} T_h={7:F3} | dE/E={8:E2} | {9:F2} Gpps ({10:F1} GFLOPS) | wall={11:F1}s",
                                t, tEnd, 100.0 * t / tEnd, step, lastRec.Rcore, lastRec.FHeavyCore,
                                lastRec.TCore, lastRec.THalo, lastRec.EDriftRel, fStep.Item3 / 38.0, fStep.Item3, swAll.Elapsed.TotalSeconds);
                        }
                    }

                    // Final diagnostics + snapshot + manifest
                    var fLast = computeForce(step);
                    lastRec = Diagnostics.Measure(ps, t, step, e0, fLast.Item1, fLast.Item2, fLast.Item3, fLast.Item4);
                    fdiag.WriteLine(lastRec.ToCsvRow());
                    fdiag.Flush();

                    var mFinal = BuildMeta(_stopRequested ? StateMeta.MAGIC_CHKP : StateMeta.MAGIC_SNAP,
                        StateMeta.FIELD_ACC | StateMeta.FIELD_POT,
                        configCrc, step, t, dt, lastRec, rng, fpgaDev, totalFpgaCycles, (ulong)swAll.ElapsedMilliseconds);
                    string finalBin = Path.Combine(outDir, string.Format("{0}_{1}_{2:D10}.bin",
                        prefix, _stopRequested ? "chk" : "snap", step));
                    StateIO.WriteAtomic(finalBin, ps, mFinal);

                    swAll.Stop();
                    WriteManifestJson(Path.Combine(outDir, prefix + "_meta.json"), cfg, fpgaDev, backend,
                        N, step, t, swAll.Elapsed.TotalSeconds, totalFpgaCycles, csumPass, csumFail,
                        firstRec, lastRec, prefix);

                    Console.WriteLine("\n[DONE] t={0:F3} step={1} wall={2:F2}s | r_core: {3:F4}->{4:F4} | f_heavy_core: {5:F3}->{6:F3} | T_core: {7:F4}->{8:F4} | dE/E={9:E2} | csum_fail={10}",
                        t, step, swAll.Elapsed.TotalSeconds, firstRec.Rcore, lastRec.Rcore,
                        firstRec.FHeavyCore, lastRec.FHeavyCore, firstRec.TCore, lastRec.TCore,
                        lastRec.EDriftRel, csumFail);
                }
            }
            finally
            {
                if (fpgaDev != null) fpgaDev.Dispose();
            }
            return 0;
        }

        private static StateMeta BuildMeta(string magic, uint flags, uint cfgCrc, ulong step, double t, double dt,
                                           DiagRecord rec, Xoshiro256 rng, GrapeFpga fpga, ulong totalCyc, ulong wallMs)
        {
            var m = new StateMeta
            {
                Magic = magic, Flags = flags, ConfigCrc = cfgCrc, Step = step,
                Time = t, Dt = dt, N = (ulong)rec.N, WallMs = wallMs,
                ETotal = rec.E,
                PipesVmp = (fpga != null) ? ((fpga.Pipes << 16) | fpga.Vmp) : 0u,
                FreqMhz = (fpga != null) ? fpga.FreqMhz : 0u,
                TotalFpgaCycles = totalCyc
            };
            m.L[0] = rec.Lx; m.L[1] = rec.Ly; m.L[2] = rec.Lz;
            Array.Copy(rng.S, m.Rng, 4);
            return m;
        }
    }
}
