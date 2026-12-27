using System.Text.RegularExpressions;

namespace RevAMPed;

// A device history is distinct from a profile's Plex history. Neither is in a
// library manifest, backup, outbound request, status string or diagnostic event.
internal sealed record Heard(string Track, long AtUtc);
internal sealed record HistoryFile(string Scope, Heard[] Plays, Guid? Qualified = null, Guid? Consent = null);
internal sealed record HistoryConsent(string Scope, Guid Permit);
internal readonly record struct ListeningEvidence(int Count, int DaysAgo);

internal sealed class ListeningHistory
{
    private readonly IPrivateStore store;
    private readonly string scope;
    private readonly string slot;
    private readonly string consentSlot;
    internal bool HasUnconfirmedData { get; private set; }
    internal bool RestartUncertain { get; private set; }
    private readonly TimeProvider clock;
    private readonly bool includeLocal;
    private HistoryFile? data;
    internal const int Limit = 10_000;
    private const long Window = 365 * 24 * 3600L;
    internal bool Enabled => data != null;

    internal ListeningHistory(IPrivateStore store, string scope, TimeProvider? clock = null)
        : this(store, scope, clock, includeLocal: false) { }

    internal ListeningHistory(IPrivateStore store, string scope, TimeProvider? clock, bool includeLocal)
    {
        if (scope is not (Library.Device or Library.Study) && !Regex.IsMatch(scope, @"\A[0-9a-f]{64}\z"))
            throw new ArgumentException(nameof(scope));
        this.store = store;
        this.scope = scope;
        slot = "history-" + scope;
        consentSlot = "consent-" + scope;
        this.clock = clock ?? TimeProvider.System;
        this.includeLocal = includeLocal;
    }

    private bool IsMine(string id) => scope switch
    {
        Library.Study => Regex.IsMatch(id, @"\At[0-9]{2}\z"),
        Library.Device => Regex.IsMatch(id, @"\A[0-9a-f]{64}\z"),
        _ => (includeLocal && Regex.IsMatch(id, @"\A[0-9a-f]{64}\z")) ||
            id.StartsWith("plex-" + scope + "-", StringComparison.Ordinal)
            && Regex.IsMatch(id, @"\Aplex-[0-9a-f]{64}-[1-9][0-9]{0,18}\z")
    };

    // A clean close can issue a one-use, purpose-bound consent receipt.
    // Consume it *before* activating collection, so a subsequent opt-out is
    // durable even if both writes and deletions then become impossible.
    internal void Load()
    {
        data = null;
        RestartUncertain = false;
        HistoryConsent? receipt;
        try
        {
            receipt = store.Read<HistoryConsent>(consentSlot);
            if (receipt != null) store.Delete(consentSlot);
        }
        catch { RestartUncertain = true; throw; }
        var saved = store.Read<HistoryFile>(slot);
        HasUnconfirmedData = saved != null;
        if (saved != null && saved.Scope != scope) throw new InvalidDataException();
        if (receipt == null) return;
        if (saved == null || receipt.Scope != scope || receipt.Permit == Guid.Empty ||
            saved.Consent != receipt.Permit) return;
        if (saved.Scope != scope || saved.Plays == null || saved.Plays.Length > Limit ||
            saved.Plays.Any(x => x == null || x.Track == null || !IsMine(x.Track))) throw new InvalidDataException();
        long now = clock.GetUtcNow().ToUnixTimeSeconds();
        var retained = Retain(saved.Plays, now);
        if (retained.Length != saved.Plays.Length)
            Publish(retained, retained.Length > 0 ? saved.Qualified : null, saved.Consent);
        else data = saved;
        HasUnconfirmedData = false;
    }

    internal void Close()
    {
        var receipt = data?.Consent;
        data = null;
        if (receipt is not Guid permit) return;
        try { store.Write(consentSlot, new HistoryConsent(scope, permit)); }
        catch { HasUnconfirmedData = true; throw; }
    }

    private static Heard[] Retain(IEnumerable<Heard> plays, long now) =>
        plays.Where(x => x.AtUtc > now - Window && x.AtUtc <= now).OrderByDescending(x => x.AtUtc).Take(Limit).ToArray();

    private void Publish(Heard[] plays, Guid? qualified = null, Guid? permit = null)
    {
        HistoryFile file = new(scope, plays, qualified, permit ?? data?.Consent ?? Guid.NewGuid());
        store.Write(slot, file);
        data = file;
        HasUnconfirmedData = false;
    }

    internal void Enable(bool enabled)
    {
        if (enabled && Enabled) return;
        data = null;
        // Revoke first. The file with listening records is never consent.
        if (RestartUncertain || store.Read<HistoryConsent>(consentSlot) != null)
        {
            try { store.Delete(consentSlot); RestartUncertain = false; }
            catch { RestartUncertain = true; throw; }
        }
        if (enabled) Publish([]);
        else
        {
            HasUnconfirmedData = true;
            store.Delete(slot);
            HasUnconfirmedData = false;
        }
    }

    internal void Clear()
    {
        if (Enabled) Publish([]);
        else Enable(false);
    }

    internal void Completed(Guid? occurrence)
    {
        if (data?.Qualified is Guid last && occurrence == last) Publish(data.Plays);
    }

    internal void Log(string trackID, Guid occurrence)
    {
        if (data == null || occurrence == Guid.Empty || data.Qualified == occurrence || !IsMine(trackID)) return;
        long now = clock.GetUtcNow().ToUnixTimeSeconds();
        Publish(Retain(data.Plays.Prepend(new(trackID, now)), now), occurrence);
    }

    internal byte[] Export()
    {
        if (data == null) throw new InvalidOperationException();
        var numbered = new Dictionary<string, int>();
        var entries = Retain(data.Plays, clock.GetUtcNow().ToUnixTimeSeconds()).Select(x =>
        {
            if (!numbered.TryGetValue(x.Track, out int label)) numbered[x.Track] = label = numbered.Count + 1;
            var time = DateTimeOffset.FromUnixTimeSeconds(x.AtUtc);
            return new { dayUtc = DateOnly.FromDateTime(time.UtcDateTime), song = $"Song {label}" };
        }).ToArray();
        return System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(new { schemaVersion = 1, plays = entries });
    }

    internal Dictionary<string, ListeningEvidence> Evidence() => Evidence(false);

    internal Dictionary<string, ListeningEvidence> MixEvidence() => Evidence(true);

    private Dictionary<string, ListeningEvidence> Evidence(bool daily)
    {
        if (data == null) return [];
        long now = clock.GetUtcNow().ToUnixTimeSeconds();
        // Keep the retention cut-off exact while freezing 30-day eligibility
        // at UTC midnight. Today's plays still have age zero.
        long reference = daily ? now - now % 86400 : now;
        return Retain(data.Plays, now).GroupBy(x => x.Track).ToDictionary(g => g.Key,
            g => new ListeningEvidence(g.Count(), (int)(Math.Max(0, reference - g.First().AtUtc) / 86400)));
    }
}

// Count newly heard intervals once per occurrence. A retry retains coverage,
// even after seeking backwards. A genuine completed repeat begins a fresh listen.
internal sealed class ListenMeter
{
    private readonly List<(long Start, long End)> covered = [];
    private Guid? entry;
    private (long Position, long Monotonic)? last;
    private long heard;
    private bool recorded;

    internal void Interrupt() => last = null;
    internal void Reset()
    {
        entry = null;
        covered.Clear();
        last = null;
        recorded = false;
        heard = 0;
    }

    internal bool Observe(Guid occurrence, bool playing, long position, long duration, long monotonic)
    {
        if (entry != occurrence) { Reset(); entry = occurrence; }
        if (!playing || recorded || position < 0 || duration is <= 0 or > 604800000 || position > duration)
        { Interrupt(); return false; }
        var before = last;
        last = (position, monotonic);
        if (before == null) return false;
        long elapsed = monotonic - before.Value.Monotonic;
        long advance = position - before.Value.Position;
        // Discard stale timer ticks, stalls, ordinary position discontinuities and
        // jumps after suspend. Credit no more than real elapsed playback time.
        if (elapsed is <= 0 or > 1500 || advance <= 0 || advance > elapsed + 100) return false;
        long start = position - Math.Min(advance, elapsed), end = position;
        int i = 0;
        while (i < covered.Count && covered[i].End < start) ++i;
        while (i < covered.Count && covered[i].Start <= end)
        {
            var item = covered[i];
            heard -= item.End - item.Start;
            start = Math.Min(start, item.Start);
            end = Math.Max(end, item.End);
            covered.RemoveAt(i);
        }
        if (covered.Count >= 4096) return false;
        covered.Insert(i, (start, end));
        heard += end - start;
        recorded = heard >= Math.Min((duration + 1) / 2, 240_000);
        return recorded;
    }
}
