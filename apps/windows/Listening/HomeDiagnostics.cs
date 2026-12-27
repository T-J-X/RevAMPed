namespace RevAMPed;

// Fixed enums only. No payloads, timestamps, names, URLs, exception text,
// credential values or listening events can enter this session-local log.
internal enum HomeStep { Directory, Switch, Verify, Renewal, Discovery }
internal enum HomeResult { Accepted, Cancelled, Failed }
internal readonly record struct HomeReceipt(HomeStep Step, HomeResult Result, PlexFault? Fault);

internal sealed partial class PlexSession
{
    private readonly Queue<HomeReceipt> checks = new();
    internal const int CheckLimit = 12;
    internal HomeReceipt[] Checks
    {
        get { lock (checks) return life.IsCancellationRequested ? [] : checks.ToArray(); }
    }

    private void Record(HomeReceipt item)
    {
        lock (checks)
        {
            if (life.IsCancellationRequested || device?.Current != true) return;
            if (checks.Count >= CheckLimit) checks.Dequeue();
            checks.Enqueue(item);
        }
    }

    private async Task<T> Check<T>(HomeStep step, Func<Task<T>> work)
    {
        try
        {
            var result = await work();
            Record(new(step, HomeResult.Accepted, null));
            return result;
        }
        catch (OperationCanceledException)
        {
            Record(new(step, HomeResult.Cancelled, null));
            throw;
        }
        catch (Exception error)
        {
            Record(new(step, HomeResult.Failed, error is PlexException failure ? failure.Fault : PlexFault.Incompatible));
            throw;
        }
    }
}
