using System.Buffers.Text;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using NSec.Cryptography;

namespace RevAMPed;

// This is the only credential representation that can be persisted. The effective
// server grant and all request/response bodies stay outside it.
internal sealed class PlexDevice : IDisposable
{
    internal const string Slot = "plex-device-v1";
    private const string PendingSlot = "plex-device-rollback-v1";
    private sealed class Registration { public long Generation; }
    private static readonly ConditionalWeakTable<IPrivateStore, Registration> Gates = new();
    private Registration? registration;
    private long generation;
    // A stale in-process player cannot borrow the next enrollment. Never
    // perform disk I/O or touch DPAPI on the native decoder thread.
    internal bool Current => registration != null &&
        Volatile.Read(ref registration.Generation) == Volatile.Read(ref generation);

    private void Bind(Registration owner)
    {
        registration = owner;
        generation = owner.Generation;
    }
    private sealed record Undo(Guid Attempt, PlexDevice Prior);
    [System.Text.Json.Serialization.JsonInclude] public Guid Revision { get; private set; }
    public int Version { get; init; } = 1;
    public Guid Client { get; init; } = Guid.NewGuid();
    public Guid Kid { get; init; } = Guid.NewGuid();
    public required byte[] Secret { get; init; }
    public string? Account { get; set; }
    public string? Token { get; set; }
    // A selection requirement may survive restart. The person, directory,
    // profile grant and PIN must never be part of the device record.
    [System.Text.Json.Serialization.JsonInclude] public bool RequiresSelection { get; private set; }

    internal static PlexDevice Create()
    {
        using var key = Key.Create(SignatureAlgorithm.Ed25519,
            new KeyCreationParameters { ExportPolicy = KeyExportPolicies.AllowPlaintextExport });
        return new PlexDevice { Secret = key.Export(KeyBlobFormat.RawPrivateKey) };
    }

    private static bool Valid(PlexDevice? device) =>
        device is { Version: 1, Secret.Length: 32 } && device.Client != Guid.Empty && device.Kid != Guid.Empty &&
        (device.Account == null ? device.Token == null && !device.RequiresSelection :
            Wire.IsID(device.Account) && device.Token != null && Wire.IsSecret(device.Token));

    private static PlexDevice? Stored(IPrivateStore store)
    {
        var current = store.Read<PlexDevice>(Slot);
        if (current == null || Valid(current)) return current;
        current.Dispose();
        throw new InvalidDataException();
    }

    private static bool SameDevice(PlexDevice a, PlexDevice b) =>
        a.Client == b.Client && a.Kid == b.Kid && CryptographicOperations.FixedTimeEquals(a.Secret, b.Secret);

    private bool Matches(PlexDevice? other) => other != null && SameDevice(this, other) &&
        Revision == other.Revision && Account == other.Account && Token == other.Token &&
        RequiresSelection == other.RequiresSelection;

    // The app owns one Windows library writer. Serialize all its sessions at
    // this store, including disconnect. A journal is an uncommitted transition,
    // never authorization. Restore only the exact attempt that created it.
    private static void Recover(IPrivateStore store)
    {
        try
        {
            var pending = store.Read<Undo>(PendingSlot);
            if (pending == null) return;
            using var prior = pending.Prior;
            if (!Valid(prior) || pending.Attempt == Guid.Empty || pending.Attempt == prior.Revision)
                throw new InvalidDataException();
            using var current = Stored(store);
            if (current != null && current.Revision == pending.Attempt && SameDevice(current, prior))
            {
                store.Write(Slot, prior);
                using var restored = Stored(store);
                if (!prior.Matches(restored)) throw new InvalidDataException();
            }
            // A newer enrollment or explicit removal takes precedence.
            store.Delete(PendingSlot);
        }
        catch (Exception) { throw new PlexException(PlexFault.Recovery); }
    }

    internal static PlexDevice? Read(IPrivateStore store)
    {
        lock (Gates.GetOrCreateValue(store))
        {
            Recover(store);
            try { return Stored(store); }
            catch (Exception) { throw new PlexException(PlexFault.Storage); }
        }
    }

    internal static PlexDevice Open(IPrivateStore store, bool create, CancellationToken ct)
    {
        var owner = Gates.GetOrCreateValue(store);
        lock (owner)
        {
            ct.ThrowIfCancellationRequested();
            if (Read(store) is { } device) { device.Bind(owner); return device; }
            if (!create) throw new PlexException(PlexFault.Account);
            var fresh = Create();
            try { store.Write(Slot, fresh); fresh.Bind(owner); return fresh; }
            catch (Exception) { fresh.Dispose(); throw new PlexException(PlexFault.Storage); }
        }
    }

    internal void Accept(IPrivateStore store, string account, string token, CancellationToken ct,
        bool requiresSelection = false)
    {
        lock (Gates.GetOrCreateValue(store))
        {
            ct.ThrowIfCancellationRequested();
            using var prior = Read(store);
            if (!Current || !Matches(prior)) throw new PlexException(PlexFault.Account);
            requiresSelection |= RequiresSelection;
            if (Token == token && Account == account && RequiresSelection == requiresSelection)
            {
                ct.ThrowIfCancellationRequested();
                return;
            }
            using var next = new PlexDevice
            {
                Client = Client, Kid = Kid, Secret = Secret.ToArray(), Revision = Guid.NewGuid(),
                Account = account, Token = token, RequiresSelection = requiresSelection
            };
            try
            {
                store.Write(PendingSlot, new Undo(next.Revision, prior!));
                ct.ThrowIfCancellationRequested();
                store.Write(Slot, next);
                using var written = Stored(store);
                if (!next.Matches(written)) throw new InvalidDataException();
                // This is the final cancellable point. Once journal removal
                // commits the grant, callers must report the saved state.
                ct.ThrowIfCancellationRequested();
                store.Delete(PendingSlot);
            }
            catch (Exception)
            {
                Recover(store);
                // A store may throw after removing the journal. Read back the
                // result so an already committed account never reports cancel.
                using var actual = Read(store);
                if (!next.Matches(actual))
                {
                    ct.ThrowIfCancellationRequested();
                    throw new PlexException(PlexFault.Storage);
                }
            }
            Volatile.Write(ref generation, Interlocked.Increment(ref registration!.Generation));
            Revision = next.Revision;
            Account = account;
            Token = token;
            RequiresSelection = requiresSelection;
        }
    }

    // Choosing a profile invalidates older players on this device even when
    // restoring the same browser authorization and the same credential bytes.
    internal void EnterPicker(CancellationToken ct)
    {
        var owner = registration ?? throw new PlexException(PlexFault.Account);
        lock (owner)
        {
            ct.ThrowIfCancellationRequested();
            if (!Current || !RequiresSelection) throw new PlexException(PlexFault.Account);
            Volatile.Write(ref generation, Interlocked.Increment(ref owner.Generation));
        }
    }

    internal static bool HasAccount(IPrivateStore store)
    {
        using var d = Read(store);
        return d?.Account != null;
    }

    internal static void Forget(IPrivateStore store)
    {
        var owner = Gates.GetOrCreateValue(store);
        lock (owner)
        {
            Interlocked.Increment(ref owner.Generation);
            try { store.Delete(Slot); store.Delete(PendingSlot); }
            catch (Exception) { throw new PlexException(PlexFault.Storage); }
        }
    }

    private Key OpenKey() => Key.Import(SignatureAlgorithm.Ed25519, Secret, KeyBlobFormat.RawPrivateKey);
    private static string Encoded(object value) => Base64Url.EncodeToString(JsonSerializer.SerializeToUtf8Bytes(value));
    internal object PublicJwk()
    {
        using var key = OpenKey();
        string x = Base64Url.EncodeToString(key.PublicKey.Export(KeyBlobFormat.RawPublicKey));
        return new { kty = "OKP", crv = "Ed25519", x, kid = Kid, alg = "EdDSA" };
    }

    internal string Sign(DateTimeOffset now, string? nonce = null)
    {
        long iat = now.ToUnixTimeSeconds(), exp = iat + 300;
        var header = Encoded(new { kid = Kid, alg = "EdDSA", typ = "JWT" });
        var claims = nonce == null ? Encoded(new { aud = "plex.tv", iss = Client, iat, exp })
            : Encoded(new { aud = "plex.tv", iss = Client, iat, exp, nonce, scope = "username" });
        var input = header + "." + claims;
        using var key = OpenKey();
        var signature = SignatureAlgorithm.Ed25519.Sign(key, Encoding.ASCII.GetBytes(input));
        return input + "." + Base64Url.EncodeToString(signature);
    }

    // Only a schedule hint. No field of this unverified body establishes a person.
    // Every new, restored and refreshed credential is checked at the account service.
    internal static DateTimeOffset Expiry(string token)
    {
        try
        {
            var pieces = token.Split('.');
            if (pieces.Length != 3 || pieces.Any(p => p.Length == 0 || !Base64Url.IsValid(p)) ||
                Wire.Parse(Base64Url.DecodeFromChars(pieces[0])).Text("alg") != "EdDSA") throw Wire.Invalid();
            var expiry = Wire.Parse(Base64Url.DecodeFromChars(pieces[1])).Integer("exp") ?? throw Wire.Invalid();
            return DateTimeOffset.FromUnixTimeSeconds(expiry);
        }
        catch (Exception) { throw new PlexException(PlexFault.Account); }
    }

    public void Dispose()
    {
        CryptographicOperations.ZeroMemory(Secret);
        Token = null;
        Account = null;
    }
}
