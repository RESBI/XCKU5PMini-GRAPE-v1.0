// ==============================================================================
// sw/GrapeHost/GrapeHost.cs
//
// Windows XDMA host verification & benchmark suite for XCKU5P Mini GRAPE.
// Reuses the board-proven XDMA.sys 2017.4 access discipline:
//   - NEVER opens the unsuffixed device path (avoids 2017.4 BSOD 0x3B)
//   - Always accesses \user (BAR0), \h2c_0, \c2h_0
//   - Compiles with stock Windows .NET Framework csc (no external toolchain)
//
// Features:
//   1. Fixes 8-bit CAP frequency wrap (300 MHz -> 44 + 256 = 300 MHz).
//   2. On-silicon FP64 Newtonian physics accuracy check (N=2048):
//      compares FPGA 17-bit LNS output against exact CPU FP64 force & potential
//      and verifies last-batch DMA XOR-16 hardware checksum bit-for-bit.
//   3. High-speed direct N-body benchmark (default N=16384, pass N on CLI e.g. 65536).
// ==============================================================================
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace GrapeHost
{
    public sealed class XdmaDevice : IDisposable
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
        SafeFileHandle hUser, hH2C, hC2H;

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

        public XdmaDevice(string basePath)
        {
            // NEVER open bare basePath (XDMA 2017.4 BSOD 0x3B)
            hUser = CreateFile(basePath + "\\user",  0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            hH2C  = CreateFile(basePath + "\\h2c_0", 0x40000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            hC2H  = CreateFile(basePath + "\\c2h_0", 0x80000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (hUser.IsInvalid || hH2C.IsInvalid || hC2H.IsInvalid)
                throw new Exception("Failed to open XDMA device nodes (check driver / warm reboot after JTAG).");
        }

        public uint ReadReg(uint offset)
        {
            long pos; byte[] buf = new byte[4]; uint n;
            SetFilePointerEx(hUser, offset, out pos, 0);
            ReadFile(hUser, buf, 4, out n, IntPtr.Zero);
            return BitConverter.ToUInt32(buf, 0);
        }

        public void WriteReg(uint offset, uint val)
        {
            long pos; byte[] buf = BitConverter.GetBytes(val); uint n;
            SetFilePointerEx(hUser, offset, out pos, 0);
            WriteFile(hUser, buf, 4, out n, IntPtr.Zero);
        }

        public void WriteDdr(long addr, byte[] data)
        {
            long pos; uint n;
            SetFilePointerEx(hH2C, addr, out pos, 0);
            if (!WriteFile(hH2C, data, (uint)data.Length, out n, IntPtr.Zero) || n != data.Length)
                throw new Exception("H2C DMA write failed at 0x" + addr.ToString("X"));
        }

        public void ReadDdr(long addr, byte[] data)
        {
            long pos; uint n;
            SetFilePointerEx(hC2H, addr, out pos, 0);
            if (!ReadFile(hC2H, data, (uint)data.Length, out n, IntPtr.Zero) || n != data.Length)
                throw new Exception("C2H DMA read failed at 0x" + addr.ToString("X"));
        }

        public void Dispose()
        {
            if (hUser != null) hUser.Dispose();
            if (hH2C  != null) hH2C.Dispose();
            if (hC2H  != null) hC2H.Dispose();
        }
    }

    class Program
    {
        static ushort ComputeLastBatchXor16(byte[] obuf, int n, int batchSize)
        {
            int lastOff = ((n - 1) / batchSize) * batchSize;
            int byteStart = lastOff * 32;
            int byteEnd = n * 32;
            ushort acc = 0;
            for (int off = byteStart; off < byteEnd; off += 2)
                acc ^= BitConverter.ToUInt16(obuf, off);
            return acc;
        }

        static void RunPhysicsVerification(XdmaDevice dev, uint freqMhz, int batchSize)
        {
            int N = 2048;
            Console.WriteLine(string.Format("\n[1/2] On-Silicon FP64 Physics Verification (N={0}) ...", N));

            uint[] px = new uint[N];
            uint[] py = new uint[N];
            uint[] pz = new uint[N];
            byte[] pbuf = new byte[N * 16];

            // Fixed-point parameters chosen to avoid 64-bit potential clamp/overflow:
            //   m_j = 2^40, eps^2 = 2^44, scale_shift = 32
            ushort mLog = (ushort)(40 * 256);
            uint eps2Log = 0xAC00; // {1'b1, 44.0 in Q7.8}
            uint scaleShift = 32;
            double mass = Math.Pow(2.0, 40.0);
            double eps2 = Math.Pow(2.0, 44.0);
            double invScale = Math.Pow(2.0, -(int)scaleShift);

            var rng = new Random(12345);
            for (int i = 0; i < N; i++)
            {
                px[i] = (uint)(rng.Next() << 1) ^ (uint)rng.Next();
                py[i] = (uint)(rng.Next() << 1) ^ (uint)rng.Next();
                pz[i] = (uint)(rng.Next() << 1) ^ (uint)rng.Next();
                Buffer.BlockCopy(BitConverter.GetBytes(px[i]), 0, pbuf, i * 16 + 0, 4);
                Buffer.BlockCopy(BitConverter.GetBytes(py[i]), 0, pbuf, i * 16 + 4, 4);
                Buffer.BlockCopy(BitConverter.GetBytes(pz[i]), 0, pbuf, i * 16 + 8, 4);
                Buffer.BlockCopy(BitConverter.GetBytes(mLog),  0, pbuf, i * 16 + 12, 2);
            }

            uint ddrJ = 0x00000000, ddrI = 0x01000000, ddrO = 0x02000000;
            dev.WriteDdr(ddrJ, pbuf);
            dev.WriteDdr(ddrI, pbuf);
            dev.WriteReg(0x24, (uint)N);
            dev.WriteReg(0x28, (uint)N);
            dev.WriteReg(0x2C, ddrI);
            dev.WriteReg(0x30, ddrJ);
            dev.WriteReg(0x34, ddrO);
            dev.WriteReg(0x38, eps2Log);
            dev.WriteReg(0x3C, scaleShift);
            Thread.Sleep(1);

            dev.WriteReg(0x20, 1); // START
            while ((dev.ReadReg(0x0C) & 1) == 0) Thread.SpinWait(100);

            uint hwCsum = dev.ReadReg(0x44) & 0xFFFF;
            ulong cyc = dev.ReadReg(0x48) | ((ulong)dev.ReadReg(0x4C) << 32);
            byte[] obuf = new byte[N * 32];
            dev.ReadDdr(ddrO, obuf);
            ushort hostCsum = ComputeLastBatchXor16(obuf, N, batchSize);

            double sumErrF2 = 0.0, sumRefF2 = 0.0;
            double sumErrP2 = 0.0, sumRefP2 = 0.0;
            double maxRelF = 0.0;

            for (int i = 0; i < N; i++)
            {
                double rfx = 0.0, rfy = 0.0, rfz = 0.0, rpot = 0.0;
                uint xi = px[i], yi = py[i], zi = pz[i];
                for (int j = 0; j < N; j++)
                {
                    int idx = unchecked((int)(px[j] - xi));
                    int idy = unchecked((int)(py[j] - yi));
                    int idz = unchecked((int)(pz[j] - zi));
                    if (idx == 0 && idy == 0 && idz == 0) continue;
                    double dx = idx, dy = idy, dz = idz;
                    double r2 = dx * dx + dy * dy + dz * dz + eps2;
                    double invR = 1.0 / Math.Sqrt(r2);
                    double invR3 = invR / r2;
                    double f = mass * invR3;
                    rfx += f * dx;
                    rfy += f * dy;
                    rfz += f * dz;
                    rpot -= mass * invR;
                }

                double hfx  = BitConverter.ToInt64(obuf, i * 32 + 0)  * invScale;
                double hfy  = BitConverter.ToInt64(obuf, i * 32 + 8)  * invScale;
                double hfz  = BitConverter.ToInt64(obuf, i * 32 + 16) * invScale;
                double hpot = BitConverter.ToInt64(obuf, i * 32 + 24) * invScale;

                double dfx = hfx - rfx, dfy = hfy - rfy, dfz = hfz - rfz;
                double eF2 = dfx * dfx + dfy * dfy + dfz * dfz;
                double rF2 = rfx * rfx + rfy * rfy + rfz * rfz;
                sumErrF2 += eF2;
                sumRefF2 += rF2;
                if (rF2 > 0.0)
                {
                    double rel = Math.Sqrt(eF2 / rF2);
                    if (rel > maxRelF) maxRelF = rel;
                }

                double dp = hpot - rpot;
                sumErrP2 += dp * dp;
                sumRefP2 += rpot * rpot;

                if (i == 0)
                {
                    Console.WriteLine(string.Format("  Sample[0] FPGA : Fx={0:E5} Fy={1:E5} Fz={2:E5} Pot={3:E5}", hfx, hfy, hfz, hpot));
                    Console.WriteLine(string.Format("  Sample[0] FP64 : Fx={0:E5} Fy={1:E5} Fz={2:E5} Pot={3:E5}", rfx, rfy, rfz, rpot));
                }
            }

            double rmsF = 100.0 * Math.Sqrt(sumErrF2 / sumRefF2);
            double rmsP = 100.0 * Math.Sqrt(sumErrP2 / sumRefP2);
            bool csumOk = (hwCsum == hostCsum);
            bool physOk = (rmsF < 0.35 && rmsP < 0.35);

            Console.WriteLine(string.Format("  DMA Checksum   : HW=0x{0:X4} Host=0x{1:X4} -> {2}",
                hwCsum, hostCsum, csumOk ? "EXACT MATCH" : "MISMATCH!"));
            Console.WriteLine(string.Format("  Force RMS err  : {0:F4}% (max={1:F4}%, GRAPE-5 spec <= 0.35%)", rmsF, 100.0 * maxRelF));
            Console.WriteLine(string.Format("  Pot   RMS err  : {0:F4}% | cycles={1} ({2:F3} ms @ {3} MHz)",
                rmsP, cyc, (cyc / (freqMhz * 1e6)) * 1e3, freqMhz));
            Console.WriteLine(string.Format("  PHYSICS CHECK  : {0}", (csumOk && physOk) ? "PASS" : "FAIL"));
        }

        static void Main(string[] args)
        {
            Console.WriteLine("XCKU5P Mini Collisionless GRAPE Host Tool (v1.0)");
            string basePath = XdmaDevice.FindBasePath();
            if (basePath == null) { Console.WriteLine("No XDMA device found."); return; }

            using (var dev = new XdmaDevice(basePath))
            {
                uint id     = dev.ReadReg(0x00);
                uint ver    = dev.ReadReg(0x04);
                uint status = dev.ReadReg(0x0C);
                uint cap    = dev.ReadReg(0x50);
                uint pipes  = cap & 0xFF;
                uint vmp    = (cap >> 8) & 0xFF;
                uint freq   = (cap >> 16) & 0xFF;
                if (freq < 100) freq += 256; // 300 MHz wraps 8-bit CAP[23:16] (300 - 256 = 44)
                uint prof   = (cap >> 24) & 0xFF;
                double peakGflops = pipes * freq * 0.038;

                Console.WriteLine(string.Format("ID=0x{0:X8} VER=0x{1:X8} STATUS=0x{2:X8}", id, ver, status));
                Console.WriteLine(string.Format("CAP: {0} pipes x {1}-way VMP @ {2} MHz (Profile {3}) -> Peak {4:F1} GFLOPS (38 ops)",
                    pipes, vmp, freq, prof, peakGflops));

                int batchSize = (int)(pipes * vmp);
                RunPhysicsVerification(dev, freq, batchSize);

                int N = (args.Length > 0) ? int.Parse(args[0]) : 16384;
                Console.WriteLine(string.Format("\n[2/2] Direct N-Body Speed Benchmark (N={0}) ...", N));
                byte[] pbuf = new byte[N * 16];
                var rng = new Random(42);
                ushort mLog = (ushort)(40 * 256);
                for (int i = 0; i < N; i++)
                {
                    Buffer.BlockCopy(BitConverter.GetBytes((uint)rng.Next()), 0, pbuf, i * 16 + 0, 4);
                    Buffer.BlockCopy(BitConverter.GetBytes((uint)rng.Next()), 0, pbuf, i * 16 + 4, 4);
                    Buffer.BlockCopy(BitConverter.GetBytes((uint)rng.Next()), 0, pbuf, i * 16 + 8, 4);
                    Buffer.BlockCopy(BitConverter.GetBytes(mLog),             0, pbuf, i * 16 + 12, 2);
                }

                uint ddrJ = 0x00000000, ddrI = 0x01000000, ddrO = 0x02000000;
                dev.WriteDdr(ddrJ, pbuf);
                dev.WriteDdr(ddrI, pbuf);
                dev.WriteReg(0x24, (uint)N);
                dev.WriteReg(0x28, (uint)N);
                dev.WriteReg(0x2C, ddrI);
                dev.WriteReg(0x30, ddrJ);
                dev.WriteReg(0x34, ddrO);
                dev.WriteReg(0x38, 0xAC00);
                dev.WriteReg(0x3C, 32);
                Thread.Sleep(1);

                var sw = Stopwatch.StartNew();
                dev.WriteReg(0x20, 1); // START
                while ((dev.ReadReg(0x0C) & 1) == 0) Thread.SpinWait(200);
                sw.Stop();

                ulong cyc = dev.ReadReg(0x48) | ((ulong)dev.ReadReg(0x4C) << 32);
                double secHw = cyc / (freq * 1e6);
                double secWall = sw.Elapsed.TotalSeconds;
                double gflopsHw = (38.0 * N * N) / (secHw * 1e9);
                double gflopsWall = (38.0 * N * N) / (secWall * 1e9);
                double eff = 100.0 * gflopsHw / peakGflops;
                uint csum = dev.ReadReg(0x44) & 0xFFFF;
                byte[] obuf = new byte[N * 32];
                dev.ReadDdr(ddrO, obuf);
                ushort hostCsum = ComputeLastBatchXor16(obuf, N, batchSize);

                Console.WriteLine(string.Format("  DONE: cycles={0} ({1:F3} ms @ {2} MHz) | wall={3:F2} ms",
                    cyc, secHw * 1e3, freq, secWall * 1e3));
                Console.WriteLine(string.Format("  PERF: sustained={0:F1} GFLOPS (wall={1:F1} GFLOPS, eff={2:F1}%) | csum=0x{3:X4} ({4})",
                    gflopsHw, gflopsWall, eff, csum, (csum == hostCsum) ? "MATCH" : "MISMATCH"));
            }
        }
    }
}
