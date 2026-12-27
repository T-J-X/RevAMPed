using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace RevAMPed;

// Implemented with current-user DPAPI on Windows. The study never opens a Plex slot.
// Callers own and zero plaintext. Slot names are fixed constants or scoped digests.
internal interface IPrivateStore
{
    byte[]? Read(string slot);
    void Write(string slot, byte[] plaintext);
    void Delete(string slot);
}

internal static class PrivateState
{
    private static readonly JsonSerializerOptions Strict = new(JsonSerializerDefaults.General)
    {
        AllowDuplicateProperties = false, MaxDepth = 16, UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow
    };

    internal static T? Read<T>(this IPrivateStore store, string slot) where T : class
    {
        var bytes = store.Read(slot);
        if (bytes == null) return null;
        try { return JsonSerializer.Deserialize<T>(bytes, Strict) ?? throw new InvalidDataException(); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    internal static void Write<T>(this IPrivateStore store, string slot, T value) where T : class
    {
        var bytes = JsonSerializer.SerializeToUtf8Bytes(value, Strict);
        try { store.Write(slot, bytes); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }
}
