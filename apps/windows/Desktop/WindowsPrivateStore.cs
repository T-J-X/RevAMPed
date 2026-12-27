using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace RevAMPed;

// One writer already owns this application's device or study library. Save only
// ciphertext. No machine-wide scope, roaming credential store or plaintext fallback.
internal sealed class WindowsPrivateStore(string directory) : IPrivateStore
{
    private const int Limit = 16 * 1024 * 1024;
    private static byte[] Purpose(string slot) => Encoding.UTF8.GetBytes("RevAMPed.Windows.private.v1/" + slot);

    private string Address(string slot)
    {
        if (!Regex.IsMatch(slot, @"\A[a-z0-9-]{1,100}\z")) throw new InvalidDataException();
        Directory.CreateDirectory(directory);
        if (File.GetAttributes(directory).HasFlag(FileAttributes.ReparsePoint)) throw new InvalidDataException();
        var path = Path.Combine(directory, slot + ".dpapi");
        if (File.Exists(path) && File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)) throw new InvalidDataException();
        return path;
    }

    public byte[]? Read(string slot)
    {
        string path = Address(slot);
        try
        {
            using var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (input.Length is <= 0 or > Limit) throw new InvalidDataException();
            byte[] sealedBytes = new byte[(int)input.Length];
            input.ReadExactly(sealedBytes);
            return ProtectedData.Unprotect(sealedBytes, Purpose(slot), DataProtectionScope.CurrentUser);
        }
        catch (FileNotFoundException) { return null; }
    }

    public void Write(string slot, byte[] plaintext)
    {
        string path = Address(slot);
        byte[] sealedBytes = ProtectedData.Protect(plaintext, Purpose(slot), DataProtectionScope.CurrentUser);
        if (sealedBytes.Length > Limit) throw new InvalidDataException();
        var staging = path + "." + Guid.NewGuid().ToString("N") + ".part";
        try
        {
            using (var output = new FileStream(staging, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                output.Write(sealedBytes);
                output.Flush(true);
            }
            File.Move(staging, path, true);
        }
        finally { File.Delete(staging); }
    }

    public void Delete(string slot) => File.Delete(Address(slot));
}
