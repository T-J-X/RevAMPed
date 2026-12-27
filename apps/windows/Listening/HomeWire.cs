using System.Globalization;
using System.Runtime.InteropServices;
using System.Security;
using System.Security.Cryptography;
using System.Text.Json;
using System.Xml;

namespace RevAMPed;

// No credential, artwork URL or membership rights leave the directory adapter.
// Reference identity binds every choice to the exact current list.
internal sealed class HomeMember(string id, string name, bool protectedProfile)
{
    internal string ID { get; } = id;
    internal string Name { get; } = name;
    internal bool Protected { get; } = protectedProfile;
}

internal static class HomePin
{
    // PasswordBox.SecurePassword supplies a disposable copy. Do not create a
    // managed PIN string. Dispose the copy and scrub both native and form buffers.
    private static bool Digits(SecureString value, Span<byte> digits)
    {
        if (value.Length != 4) return false;
        var pointer = Marshal.SecureStringToGlobalAllocUnicode(value);
        try
        {
            for (int i = 0; i < 4; ++i)
            {
                short number = Marshal.ReadInt16(pointer, i * sizeof(char));
                if (number is < 48 or > 57) return false;
                if (!digits.IsEmpty) digits[i] = (byte)number;
            }
            return true;
        }
        finally
        {
            // Clear the full allocation even if an embedded NUL truncated it.
            for (int i = 0; i < 4; ++i) Marshal.WriteInt16(pointer, i * sizeof(char), 0);
            Marshal.ZeroFreeGlobalAllocUnicode(pointer);
        }
    }

    internal static bool Valid(SecureString value) => Digits(value, []);

    internal static byte[] Body(HomeMember member, SecureString? pin)
    {
        if (!member.Protected)
        {
            if (pin != null) throw new PlexException(PlexFault.HomeRejected);
            return [];
        }
        var body = new byte[8];
        try
        {
            "pin="u8.CopyTo(body);
            if (pin == null || !Digits(pin, body.AsSpan(4))) throw new PlexException(PlexFault.HomePin);
            return body;
        }
        catch
        {
            CryptographicOperations.ZeroMemory(body);
            throw;
        }
    }
}

internal static class HomeWire
{
    internal const int Limit = 1024 * 1024;
    private const int MaximumMembers = 100;

    private static HomeMember Member(string id, string? name, bool? locked)
    {
        name ??= "Home member";
        if (!Wire.IsID(id) || locked == null || name.Length > 256 || string.IsNullOrWhiteSpace(name) ||
            name.Any(c => char.IsControl(c) || char.GetUnicodeCategory(c) == UnicodeCategory.Format))
            throw Wire.Invalid();
        return new(id, name, locked.Value);
    }

    private static bool Present(JsonElement value, string key) => value.Field(key).ValueKind != JsonValueKind.Undefined;

    private static HomeMember[] DirectoryJson(byte[] data)
    {
        var box = Wire.Parse(data);
        if (Present(box, "MediaContainer"))
        {
            if (Present(box, "User") || Present(box, "users")) throw Wire.Invalid();
            box = box.Field("MediaContainer");
        }
        if (Present(box, "User") == Present(box, "users")) throw Wire.Invalid();
        var items = box.Items(Present(box, "User") ? "User" : "users");
        if (items.Length > MaximumMembers || (Present(box, "size") && box.Integer("size") != items.Length))
            throw Wire.Invalid();
        return items.Select(user => Member(user.NumberID("id"), user.Optional("title") ??
            user.Optional("friendlyName") ?? user.Optional("username"), user.Flag("protected"))).ToArray();
    }

    private static string TokenJson(byte[] data, string expected)
    {
        var item = Wire.Parse(data);
        if (Present(item, "User") || Present(item, "user"))
        {
            if (Present(item, "User") == Present(item, "user") || Present(item, "id") ||
                Present(item, "authenticationToken")) throw Wire.Invalid();
            item = item.Field(Present(item, "User") ? "User" : "user");
        }
        if (Present(item, "id") && item.NumberID("id") != expected)
            throw new PlexException(PlexFault.HomeMismatch);
        return item.Secret("authenticationToken");
    }

    private static string? ReadXml(byte[] data, string? expected, List<HomeMember> directory)
    {
        using var stream = new MemoryStream(data, false);
        using var reader = XmlReader.Create(stream, new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = Limit,
            MaxCharactersFromEntities = 1024, IgnoreProcessingInstructions = true, IgnoreComments = true
        });
        int? count = null;
        string? token = null;
        while (reader.Read())
        {
            if (reader.NodeType != XmlNodeType.Element) continue;
            if (reader.Depth > 16 || reader.AttributeCount > 128 || reader.NamespaceURI != "") throw Wire.Invalid();
            if (expected == null && reader.Depth == 0)
            {
                if (reader.Name != "MediaContainer") throw Wire.Invalid();
                if (reader.GetAttribute("size") is string size)
                    count = int.TryParse(size, NumberStyles.None, CultureInfo.InvariantCulture, out var n) &&
                        n is >= 0 and <= MaximumMembers ? n : throw Wire.Invalid();
                continue;
            }
            if (reader.Depth != (expected == null ? 1 : 0))
            {
                // Some successful responses include subscription details.
                if (reader.Name is "User" or "user" or "MediaContainer") throw Wire.Invalid();
                continue;
            }
            var id = reader.GetAttribute("id");
            if (expected != null)
            {
                if (reader.Name is not ("User" or "user") || token != null) throw Wire.Invalid();
                if (id != null && id != expected) throw new PlexException(PlexFault.HomeMismatch);
                token = reader.GetAttribute("authenticationToken") ?? throw Wire.Invalid();
            }
            else
            {
                if (reader.Name != "User" || id == null || directory.Count >= MaximumMembers) throw Wire.Invalid();
                var label = reader.GetAttribute("title") ?? reader.GetAttribute("friendlyName") ?? reader.GetAttribute("username");
                directory.Add(Member(id, label, reader.GetAttribute("protected") switch
                { "1" or "true" => true, "0" or "false" => false, _ => null }));
            }
        }
        if (count.HasValue && count != directory.Count) throw Wire.Invalid();
        return token;
    }

    internal static HomeMember[] Directory(byte[] data, bool xml)
    {
        HomeMember[] people;
        try
        {
            if (!xml) people = DirectoryJson(data);
            else
            {
                var members = new List<HomeMember>();
                ReadXml(data, null, members);
                people = members.ToArray();
            }
        }
        catch (XmlException) { throw Wire.Invalid(); }
        if (people.Length == 0 || people.DistinctBy(p => p.ID).Count() != people.Length) throw Wire.Invalid();
        return people;
    }

    internal static string Token(byte[] data, bool xml, string expected)
    {
        try
        {
            string? token = xml ? ReadXml(data, expected, []) : TokenJson(data, expected);
            return token != null && Wire.IsSecret(token) ? token : throw Wire.Invalid();
        }
        catch (XmlException) { throw Wire.Invalid(); }
    }
}
