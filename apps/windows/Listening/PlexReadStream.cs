using System.Security.Cryptography;

namespace RevAMPed;

// At most one read-ahead block lives in the active decoder. No spool file,
// downloader, secondary listener, persistent cache or playback proxy.
internal sealed class PlexReadStream : Stream
{
    internal const int Block = 256 * 1024;
    private readonly Func<long, int, CancellationToken, Task<byte[]>> read;
    private readonly SemaphoreSlim reads = new(1, 1);
    private readonly Func<bool> permitsRead;
    private readonly CancellationTokenSource lifetime;
    private readonly CancellationToken token;
    private readonly object sync = new();
    private byte[] buffer = [];
    private long position, from, epoch, loaded;
    internal string Mime { get; }
    internal StreamEntity Entity { get; }
    internal PlexException? Failure { get; private set; }

    internal PlexReadStream(long size, string mime, CancellationToken session, CancellationToken player,
        Func<long, int, CancellationToken, Task<byte[]>> read, Func<bool> permitsRead, StreamEntity entity)
    {
        Entity = entity;
        this.permitsRead = permitsRead;
        lifetime = CancellationTokenSource.CreateLinkedTokenSource(session, player);
        token = lifetime.Token;
        token.Register(() => { lock (sync) Purge(); });
        this.read = read;
        Length = size;
        Mime = mime;
    }

    private void Purge() { CryptographicOperations.ZeroMemory(buffer); buffer = []; }
    public override long Length { get; }
    public override long Position { get { lock (sync) return position; } set => Seek(value, SeekOrigin.Begin); }
    public override bool CanRead => !token.IsCancellationRequested;
    internal bool CanDispatch => CanRead && Failure == null && permitsRead();
    public override bool CanSeek => CanRead;
    public override bool CanWrite => false;
    public override void Flush() { }
    public override void SetLength(long value) => throw new NotSupportedException();
    public override void Write(byte[] bytes, int offset, int count) => throw new NotSupportedException();

    public override long Seek(long offset, SeekOrigin origin)
    {
        lock (sync)
        {
            token.ThrowIfCancellationRequested();
            long basis = origin switch
            {
                SeekOrigin.Current => position, SeekOrigin.Begin => 0, SeekOrigin.End => Length,
                _ => throw new ArgumentOutOfRangeException(nameof(origin))
            };
            if (offset < -basis || offset > Length - basis) throw new IOException();
            ++epoch;
            return position = basis + offset;
        }
    }

    private int CopyBlock(Memory<byte> target, CancellationToken ct)
    {
        int offset = (int)(position - from);
        int n = Math.Min(target.Length, buffer.Length - offset);
        buffer.AsMemory(offset, n).CopyTo(target);
        // A concurrent range or metadata request may have invalidated the
        // shared grant during the copy. Never publish bytes across that edge.
        if (ct.IsCancellationRequested || !permitsRead())
        {
            CryptographicOperations.ZeroMemory(target.Span[..n]);
            Purge();
            ct.ThrowIfCancellationRequested();
            throw new PlexException(PlexFault.Unavailable);
        }
        position += n;
        return n;
    }

    public override async ValueTask<int> ReadAsync(Memory<byte> target, CancellationToken cancellationToken = default)
    {
        using var operation = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, token);
        var ct = operation.Token;
        await reads.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            long cursor, admission;
            lock (sync)
            {
                ct.ThrowIfCancellationRequested();
                if (target.IsEmpty || position == Length) return 0;
                if (permitsRead() && position >= from && position - from < buffer.Length && Environment.TickCount64 - loaded < 10_000)
                    return CopyBlock(target, ct);
                cursor = position;
                admission = epoch;
                Purge();
            }
            int count = (int)Math.Min(Length - cursor, Block);
            var bytes = await read(cursor, count, ct).ConfigureAwait(false);
            lock (sync)
            {
                if (ct.IsCancellationRequested || admission != epoch || bytes.Length != count || !permitsRead())
                {
                    CryptographicOperations.ZeroMemory(bytes);
                    if (bytes.Length != count) throw Wire.Invalid();
                    if (!ct.IsCancellationRequested && admission == epoch) throw new PlexException(PlexFault.Unavailable);
                    throw new OperationCanceledException(ct);
                }
                buffer = bytes;
                from = cursor;
                loaded = Environment.TickCount64;
                return CopyBlock(target, ct);
            }
        }
        catch (PlexException ex)
        {
            Failure = ex;
            if (!token.IsCancellationRequested) lifetime.Cancel();
            throw new IOException(ex.Message);
        }
        finally { reads.Release(); }
    }

    public override Task<int> ReadAsync(byte[] bytes, int offset, int count, CancellationToken cancellationToken) =>
        ReadAsync(bytes.AsMemory(offset, count), cancellationToken).AsTask();

    public override int Read(byte[] bytes, int offset, int count) =>
        ReadAsync(bytes.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();

    protected override void Dispose(bool disposing)
    {
        if (disposing && !lifetime.IsCancellationRequested) lifetime.Cancel();
        if (disposing) lifetime.Dispose();
        base.Dispose(disposing);
    }
}
