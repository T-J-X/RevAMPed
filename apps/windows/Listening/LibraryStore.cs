using System.Text.Json;

namespace RevAMPed;

// One writer per Windows user and source scope. Publish only after atomic commit.
// A malformed or newer state blocks opening. Never replace it with an empty library.
public sealed class LibraryStore : IDisposable
{
    private readonly string scope;
    private readonly string path;
    private readonly FileStream writer;
    private const int MaxBytes = 64 * 1024 * 1024;

    public LibraryStore(string dataRoot, string scope)
    {
        if (scope is not (Library.Device or Library.Study)) throw new InvalidDataException();
        this.scope = scope;
        string directory = Path.Combine(dataRoot, scope);
        Directory.CreateDirectory(directory);
        path = Path.Combine(directory, "library.json");
        writer = new FileStream(Path.Combine(directory, ".writer"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
    }

    public Library? Read()
    {
        if (!File.Exists(path))
        {
            if (File.Exists(path + ".previous")) throw new InvalidDataException();
            return null;
        }
        using var stream = File.OpenRead(path);
        if (stream.Length > MaxBytes) throw new InvalidDataException();
        try
        {
            var data = JsonSerializer.Deserialize<Library>(stream, JsonSerializerOptions.Web) ?? throw new InvalidDataException();
            data.Validate(scope);
            return data;
        }
        catch (Exception e) when (e is JsonException or ArgumentException or NullReferenceException or OverflowException)
        { throw new InvalidDataException("The library could not be validated.", e); }
    }

    public void Commit(Library candidate)
    {
        ObjectDisposedException.ThrowIf(writer.SafeFileHandle.IsClosed, this);
        candidate.Validate(scope);
        var staging = path + $".{Guid.NewGuid():N}.part";
        try
        {
            using (var file = new FileStream(staging, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(file, candidate, JsonSerializerOptions.Web);
                if (file.Length > MaxBytes) throw new InvalidDataException();
                file.Flush(true);
            }
            if (File.Exists(path)) File.Replace(staging, path, path + ".previous");
            else File.Move(staging, path);
        }
        finally { File.Delete(staging); }
    }

    public void Dispose() => writer.Dispose();
}
