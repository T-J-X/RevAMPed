using System.Windows.Threading;
using Windows.Media;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.Storage.FileProperties;

namespace RevAMPed;

internal static class MediaProbe
{
    // Only called on private staged copies selected through the native picker.
    public static async Task<MediaInfo> Inspect(string path, CancellationToken cancellation)
    {
        using var guard = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        guard.CancelAfter(TimeSpan.FromSeconds(25));
        var token = guard.Token;
        var file = await StorageFile.GetFileFromPathAsync(path).AsTask(token);
        using var source = MediaSource.CreateFromStorageFile(file);
        var item = new MediaPlaybackItem(source);
        await source.OpenAsync().AsTask(token);
        if (!source.IsOpen || item.AudioTracks.Count == 0 || item.VideoTracks.Count > 0)
            throw new InvalidDataException();
        var first = item.AudioTracks[0];
        if (first.SupportInfo.DecoderStatus != MediaDecoderStatus.FullySupported)
            throw new NotSupportedException();
        var audio = first.GetEncodingProperties();
        var facts = new List<string>();
        var codec = string.IsNullOrWhiteSpace(audio.Subtype) ? null : audio.Subtype;
        string? container = null;
        try
        {
            var profile = await Windows.Media.MediaProperties.MediaEncodingProfile.CreateFromFileAsync(file).AsTask(token);
            if (!string.IsNullOrWhiteSpace(profile.Container?.Subtype)) container = profile.Container.Subtype;
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        { /* No reported container. A filename extension cannot establish it. */ }
        if (codec != null) facts.Add(codec);
        if (container != null) facts.Add(container);
        var quality = SourceQuality.FromWindows(audio.BitsPerSample, audio.SampleRate, audio.Bitrate);
        if (quality?.Bits is int depth) facts.Add($"{depth} bit");
        if (quality?.Hertz is double hz) facts.Add($"{hz:N0} Hz");
        if (quality?.Kbps is int kbps) facts.Add($"{kbps} kbps");
        if (audio.ChannelCount > 0) facts.Add($"{audio.ChannelCount} ch");
        long? ms = (long?)source.Duration?.TotalMilliseconds;
        if (ms is <= 0 or > 604800000) ms = null;

        var tags = await file.Properties.GetMusicPropertiesAsync().AsTask(token);
        var title = tags.Title;
        if (string.Equals(title?.Trim(), file.DisplayName, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(title?.Trim(), file.Name, StringComparison.OrdinalIgnoreCase)) title = null;
        byte[]? picture = null;
        string[]? colours = null;
        try
        {
            using var image = await file.GetThumbnailAsync(ThumbnailMode.MusicView, 720,
                ThumbnailOptions.UseCurrentScale).AsTask(token);
            if (image is { Type: ThumbnailType.Image, Size: > 0 and <= 2097152,
                OriginalWidth: > 0 and <= 8192, OriginalHeight: > 0 and <= 8192 })
            {
                using var input = image.AsStreamForRead();
                var bytes = new byte[(int)image.Size];
                await input.ReadExactlyAsync(bytes, token);
                colours = CoverArt.ExtractPalette(bytes);
                picture = bytes;
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        { /* Missing artwork never changes audio eligibility. */ }

        return new(title, tags.Artist, tags.Album, tags.AlbumArtist, tags.Genre.FirstOrDefault(),
            tags.Year is > 0 and <= 9999 ? (int)tags.Year : null, ms, string.Join(" · ", facts),
            tags.TrackNumber is > 0 and <= 9999 ? (int)tags.TrackNumber : null, null, picture, colours)
        {
            Codec = codec, Container = container, Quality = quality, AdditionalGenres = tags.Genre.Skip(1).Take(63).ToArray()
        };
    }
}

internal enum Transport { Idle, Opening, Playing, Paused, Buffering, Failed }

// UI thread owns the authority. WinRT events are marshalled through the ticket of the
// occurrence that registered them. The previous player is torn down before creating one.
internal sealed class MediaBackend(Dispatcher dispatcher, Vault vault) : IDisposable
{
    private readonly PlaybackGeneration generation = new();
    private CancellationTokenSource? opening;
    private FileStream? lease;
    private PlexReadStream? network;
    private Windows.Storage.Streams.IRandomAccessStream? remoteSource;
    private bool seeking;
    public event Action? Discontinuity;
    public bool Advancing => State == Transport.Playing && !seeking && playWhenOpen &&
        player?.PlaybackSession.PlaybackState == MediaPlaybackState.Playing && player.Volume > 0 && !player.IsMuted;
    private MediaPlayer? player;
    private MediaSource? source;
    private SystemMediaTransportControls? controls;
    private bool playWhenOpen;
    private long resumeAt;
    private double volume = .35;
    public Transport State { get; private set; }
    public Guid? EntryID { get; private set; }
    public string? ResumeFingerprint => network?.Entity.Fingerprint;
    public bool CanSeek => player?.PlaybackSession.CanSeek == true && DurationMs > 0;
    public long PositionMs => State == Transport.Opening ? resumeAt : (long)(player?.PlaybackSession.Position.TotalMilliseconds ?? 0);
    public long DurationMs => (long)(player?.PlaybackSession.NaturalDuration.TotalMilliseconds ?? 0);
    public bool WantsPlay => State == Transport.Opening ? playWhenOpen : State is Transport.Playing or Transport.Buffering;
    public event Action? Changed;
    public event Action? Ended;
    public event Action<string>? Problem;
    public event Action<Occurrence, Track, bool, SystemMediaTransportControlsButton>? Command;
    public event Action<Track>? OriginalUnavailable;

    public void Volume(double value)
    {
        volume = Math.Clamp(value, 0, 1);
        if (player != null) player.Volume = volume;
    }

    public void SetPlaying(bool play)
    {
        if (!play) Discontinuity?.Invoke();
        playWhenOpen = play;
        if (State != Transport.Opening && player != null)
        {
            try { if (play) player.Play(); else player.Pause(); }
            catch (Exception) { Fail("Windows couldn’t change playback. Try playing the track again."); }
        }
        Changed?.Invoke();
    }

    public void Seek(long milliseconds)
    {
        if (player == null || !CanSeek) return;
        Discontinuity?.Invoke();
        seeking = true;
        try { player.PlaybackSession.Position = TimeSpan.FromMilliseconds(Math.Clamp(milliseconds, 0, DurationMs)); }
        catch (Exception) { seeking = false; Problem?.Invoke("Seeking is unavailable for this recording."); }
    }

    public void UpdateCommands(bool previous, bool next)
    {
        if (controls == null) return;
        try
        {
            controls.IsPreviousEnabled = previous;
            controls.IsNextEnabled = next;
        }
        catch (Exception) { controls = null; }
    }

    public async Task Start(Occurrence entry, Track track, long position, string? previousFingerprint, PlexSession? service)
    {
        Stop();
        long ticket = generation.Bind(entry.Id);
        EntryID = entry.Id;
        bool Current() => generation.Accept(ticket, entry.Id);
        void Post(Action action)
        {
            if (!dispatcher.HasShutdownStarted)
                dispatcher.InvokeAsync(() => { if (Current()) action(); });
        }

        resumeAt = position;
        playWhenOpen = true;
        State = Transport.Opening;
        Changed?.Invoke();
        opening = new CancellationTokenSource();
        var token = opening.Token;
        try
        {
            if (track.Remote)
            {
                if (service == null || track.Bytes == 0) throw new PlexException(PlexFault.Unsupported);
                var opened = await service.OpenStream(track.Id, token);
                if (!Current() || service.Lifetime.IsCancellationRequested) { opened.Dispose(); return; }
                network = opened;
                remoteSource = network.AsRandomAccessStream();
                source = MediaSource.CreateFromStream(remoteSource, network.Mime);
            }
            else
            {
                FileStream stream;
                try { stream = await vault.OpenVerified(track, token); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException)
                {
                    if (Current()) OriginalUnavailable?.Invoke(track);
                    throw;
                }
                if (!Current()) { await stream.DisposeAsync(); return; }
                lease = stream;
                var file = await StorageFile.GetFileFromPathAsync(vault.PathFor(track)).AsTask(token);
                if (!Current()) return;
                source = MediaSource.CreateFromStorageFile(file);
            }
            var next = new MediaPlayer { AutoPlay = false, Volume = volume };
            player = next;
            next.CommandManager.IsEnabled = false;
            next.MediaFailed += (_, _) => Post(() => Fail(network?.Failure?.Message ??
                (track.Remote ? "Windows couldn’t open this direct stream. Check format support and the server connection."
                    : "Windows couldn’t decode this audio. Try a different original.")));
            next.PlaybackSession.SeekCompleted += (_, _) => Post(() =>
            {
                Discontinuity?.Invoke();
                seeking = false;
            });
            next.MediaEnded += (_, _) => Post(() => { Stop(); Ended?.Invoke(); });
            next.MediaOpened += (_, _) => Post(() =>
            {
                try
                {
                    var session = next.PlaybackSession;
                    if (session.IsProtected)
                    {
                        Fail("This recording requires protected playback. Choose an unprotected original.");
                        return;
                    }
                    State = Transport.Paused;
                    if (track.Remote && resumeAt > 0)
                    {
                        resumeAt = network?.Entity.Resume(resumeAt, previousFingerprint) ?? 0;
                        if (resumeAt == 0) Problem?.Invoke("The previous recording version couldn’t be confirmed. Starting from the beginning.");
                    }
                    if (resumeAt > 0 && resumeAt < DurationMs) Seek(resumeAt);
                    if (playWhenOpen) next.Play();
                    Changed?.Invoke();
                }
                catch (Exception) { Fail("Windows couldn’t start playback. Check your audio output."); }
            });
            next.PlaybackSession.PlaybackStateChanged += (_, _) => Post(() =>
            {
                if (State == Transport.Opening) return;
                Discontinuity?.Invoke();
                State = next.PlaybackSession.PlaybackState switch
                {
                    MediaPlaybackState.Playing => Transport.Playing,
                    MediaPlaybackState.Buffering => Transport.Buffering,
                    _ => Transport.Paused
                };
                if (controls != null)
                {
                    try
                    {
                        controls.PlaybackStatus = State switch
                        {
                            Transport.Playing => MediaPlaybackStatus.Playing,
                            Transport.Buffering => MediaPlaybackStatus.Changing,
                            _ => MediaPlaybackStatus.Paused
                        };
                    }
                    catch (Exception) { controls = null; }
                }
                Changed?.Invoke();
            });

            // System media commands use the same queue as the visible transport.
            try
            {
                var system = next.SystemMediaTransportControls;
                system.ButtonPressed += (_, args) =>
                {
                    var button = args.Button;
                    Post(() => Command?.Invoke(entry, track,
                        track.Remote ? network?.CanDispatch == true : lease?.CanRead == true, button));
                };
                system.IsEnabled = true;
                system.IsPlayEnabled = system.IsPauseEnabled = true;
                var display = system.DisplayUpdater;
                display.Type = MediaPlaybackType.Music;
                display.MusicProperties.Title = track.Title;
                display.MusicProperties.Artist = track.Artist ?? "";
                display.MusicProperties.AlbumTitle = track.Album ?? "";
                display.Update();
                controls = system;
            }
            catch (Exception) { Problem?.Invoke("Media keys aren’t available. Use the player controls here."); }
            next.Source = source;
            Changed?.Invoke();
            await Task.Delay(TimeSpan.FromSeconds(30), token);
            if (Current() && State == Transport.Opening) Fail("Opening took too long. Try the recording again.");
        }
        catch (OperationCanceledException) when (!Current()) { }
        catch (PlexException ex) { if (Current()) Fail(ex.Message); }
        catch (Exception)
        {
            if (Current()) Fail(track.Remote ? "The stream couldn’t open. Check your connection or try another track."
                : "This original is missing, changed or unavailable. Add the original again to repair it.");
        }
    }

    private void Fail(string message)
    {
        Stop();
        State = Transport.Failed;
        Problem?.Invoke(message);
        Changed?.Invoke();
    }

    public void Stop()
    {
        generation.Bind(null);
        Discontinuity?.Invoke();
        seeking = false;
        EntryID = null;
        opening?.Cancel();
        opening?.Dispose();
        opening = null;
        if (controls != null)
        {
            try
            {
                controls.IsEnabled = false;
                controls.PlaybackStatus = MediaPlaybackStatus.Stopped;
                controls.DisplayUpdater.ClearAll();
                controls.DisplayUpdater.Update();
            }
            catch (Exception) { /* A removed system session does not own the player. */ }
        }
        controls = null;
        if (player != null)
        {
            try { player.Pause(); player.Source = null; }
            catch (Exception) { /* A removed output may already have closed the source. */ }
            finally { player.Dispose(); player = null; }
        }
        source?.Dispose();
        source = null;
        remoteSource?.Dispose();
        remoteSource = null;
        network?.Dispose();
        network = null;
        lease?.Dispose();
        lease = null;
        State = Transport.Idle;
    }

    public void Dispose() => Stop();
}
