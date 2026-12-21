// IPA 해석용 도우미: plist(바이너리/XML) 파서와 Xcode CgBI PNG 변환기.
// Windows PowerShell 5.1의 Add-Type(C# 5)으로 컴파일되므로 최신 C# 문법은 쓰지 않는다.
using System;
using System.Collections;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;
using System.Xml;

public static class IpaPlist
{
    public static object Parse(byte[] data)
    {
        if (data.Length >= 8 && Encoding.ASCII.GetString(data, 0, 6) == "bplist")
            return new BinaryReaderImpl(data).ReadRoot();
        return ParseXml(data);
    }

    static object ParseXml(byte[] data)
    {
        XmlReaderSettings settings = new XmlReaderSettings();
        settings.DtdProcessing = DtdProcessing.Ignore; // Apple DTD를 내려받지 않는다
        settings.XmlResolver = null;
        XmlDocument doc = new XmlDocument();
        doc.XmlResolver = null;
        using (XmlReader reader = XmlReader.Create(new MemoryStream(data), settings)) doc.Load(reader);
        foreach (XmlNode n in doc.DocumentElement.ChildNodes)
            if (n is XmlElement) return FromXml((XmlElement)n);
        throw new InvalidDataException("빈 plist입니다.");
    }

    static object FromXml(XmlElement e)
    {
        switch (e.Name)
        {
            case "dict":
                Hashtable dict = new Hashtable();
                string key = null;
                foreach (XmlNode n in e.ChildNodes)
                {
                    XmlElement c = n as XmlElement;
                    if (c == null) continue;
                    if (c.Name == "key") key = c.InnerText;
                    else dict[key] = FromXml(c);
                }
                return dict;
            case "array":
                List<object> list = new List<object>();
                foreach (XmlNode n in e.ChildNodes)
                    if (n is XmlElement) list.Add(FromXml((XmlElement)n));
                return list.ToArray();
            case "true": return true;
            case "false": return false;
            case "integer": return long.Parse(e.InnerText, CultureInfo.InvariantCulture);
            case "real": return double.Parse(e.InnerText, CultureInfo.InvariantCulture);
            case "date": return DateTime.Parse(e.InnerText, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal);
            case "data": return Convert.FromBase64String(e.InnerText);
            default: return e.InnerText;
        }
    }

    class BinaryReaderImpl
    {
        readonly byte[] d;
        readonly int offsetSize, refSize;
        readonly long count, top, table;

        public BinaryReaderImpl(byte[] data)
        {
            d = data;
            int t = d.Length - 32;
            offsetSize = d[t + 6];
            refSize = d[t + 7];
            count = UInt(t + 8, 8);
            top = UInt(t + 16, 8);
            table = UInt(t + 24, 8);
        }

        public object ReadRoot() { return Read(top, 0); }

        long UInt(long pos, int size)
        {
            long v = 0;
            for (int i = 0; i < size; i++) v = (v << 8) | d[pos + i];
            return v;
        }

        object Read(long index, int depth)
        {
            if (index < 0 || index >= count || depth > 64) throw new InvalidDataException("손상된 바이너리 plist입니다.");
            long p = UInt(table + index * offsetSize, offsetSize);
            int type = d[p] >> 4, info = d[p] & 15;
            p++;
            if (type == 0) return info == 9 ? (object)true : info == 8 ? (object)false : null;
            if (type == 1) return UInt(p, 1 << info);
            if (type == 2 || type == 3)
            {
                byte[] b = new byte[1 << info];
                Array.Copy(d, p, b, 0, b.Length);
                Array.Reverse(b);
                double v = b.Length == 4 ? BitConverter.ToSingle(b, 0) : BitConverter.ToDouble(b, 0);
                if (type == 2) return v;
                return new DateTime(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(v);
            }
            if (type == 8) return UInt(p, info + 1);

            long n = info;
            if (info == 15)
            {
                int size = 1 << (d[p] & 15);
                n = UInt(p + 1, size);
                p += 1 + size;
            }
            if (n < 0 || n > d.Length) throw new InvalidDataException("손상된 바이너리 plist입니다.");
            switch (type)
            {
                case 4: byte[] raw = new byte[n]; Array.Copy(d, p, raw, 0, n); return raw;
                case 5: return Encoding.ASCII.GetString(d, (int)p, (int)n);
                case 6: return Encoding.BigEndianUnicode.GetString(d, (int)p, (int)n * 2);
                case 7: return Encoding.UTF8.GetString(d, (int)p, (int)n);
                case 10:
                case 12:
                    object[] list = new object[n];
                    for (long i = 0; i < n; i++) list[i] = Read(UInt(p + i * refSize, refSize), depth + 1);
                    return list;
                case 13:
                    Hashtable dict = new Hashtable();
                    for (long i = 0; i < n; i++)
                        dict[Read(UInt(p + i * refSize, refSize), depth + 1)] = Read(UInt(p + (n + i) * refSize, refSize), depth + 1);
                    return dict;
            }
            throw new InvalidDataException("지원하지 않는 plist 형식입니다.");
        }
    }
}

public static class IpaPng
{
    static int Int(byte[] d, int p) { return (d[p] << 24) | (d[p + 1] << 16) | (d[p + 2] << 8) | d[p + 3]; }

    // Xcode가 최적화한 PNG(CgBI)는 Safari 외 브라우저에서 깨지므로 표준 PNG로 되돌린다.
    public static byte[] Normalize(byte[] d)
    {
        if (d.Length < 33 || d[0] != 0x89 || d[1] != 0x50) throw new InvalidDataException("PNG 파일이 아닙니다.");
        if (Encoding.ASCII.GetString(d, 12, 4) != "CgBI") return d;

        int w = 0, h = 0, channels = 0;
        MemoryStream idat = new MemoryStream();
        for (int p = 8; p + 12 <= d.Length; )
        {
            int len = Int(d, p);
            string type = Encoding.ASCII.GetString(d, p + 4, 4);
            if (type == "IHDR")
            {
                w = Int(d, p + 8);
                h = Int(d, p + 12);
                int color = d[p + 17];
                if (d[p + 16] != 8 || d[p + 20] != 0 || (color != 6 && color != 2))
                    throw new InvalidDataException("지원하지 않는 CgBI PNG 형식입니다.");
                channels = color == 6 ? 4 : 3;
            }
            else if (type == "IDAT") idat.Write(d, p + 8, len);
            else if (type == "IEND") break;
            p += 12 + len;
        }

        int stride = w * channels;
        byte[] raw = new byte[(stride + 1) * h];
        idat.Position = 0;
        using (DeflateStream z = new DeflateStream(idat, CompressionMode.Decompress))
            for (int off = 0; off < raw.Length; )
            {
                int got = z.Read(raw, off, raw.Length - off);
                if (got == 0) throw new InvalidDataException("PNG 데이터가 잘렸습니다.");
                off += got;
            }

        byte[] prev = new byte[stride];
        // CgBI 픽셀은 BGR(A) 순서에 알파가 미리 곱해져 있어 GDI+의 PArgb와 배치가 같다.
        PixelFormat format = channels == 4 ? PixelFormat.Format32bppPArgb : PixelFormat.Format24bppRgb;
        using (Bitmap bmp = new Bitmap(w, h, format))
        {
            BitmapData bits = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, format);
            for (int y = 0; y < h; y++)
            {
                int src = y * (stride + 1);
                int filter = raw[src++];
                byte[] row = new byte[stride];
                for (int x = 0; x < stride; x++)
                {
                    int a = x >= channels ? row[x - channels] : 0;
                    int b = prev[x];
                    int c = x >= channels ? prev[x - channels] : 0;
                    int add = 0;
                    if (filter == 1) add = a;
                    else if (filter == 2) add = b;
                    else if (filter == 3) add = (a + b) / 2;
                    else if (filter == 4)
                    {
                        int pa = Math.Abs(b - c), pb = Math.Abs(a - c), pc = Math.Abs(a + b - 2 * c);
                        add = pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
                    }
                    row[x] = (byte)(raw[src + x] + add);
                }
                Marshal.Copy(row, 0, new IntPtr(bits.Scan0.ToInt64() + (long)y * bits.Stride), stride);
                prev = row;
            }
            bmp.UnlockBits(bits);
            using (Bitmap output = bmp.Clone(new Rectangle(0, 0, w, h), channels == 4 ? PixelFormat.Format32bppArgb : format))
            {
                MemoryStream ms = new MemoryStream();
                output.Save(ms, ImageFormat.Png);
                return ms.ToArray();
            }
        }
    }
}
