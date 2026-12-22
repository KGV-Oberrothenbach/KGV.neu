using System.Text.Json;
using KGV.Maui.Models;

namespace KGV.Maui.Services.PendingPhotos;

public sealed class PendingPhotoQueue
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        WriteIndented = true
    };

    private readonly object _sync = new();
    private readonly string _queueFilePath;

    public PendingPhotoQueue() : this(Path.Combine(PendingPhotoStorage.GetPendingRootDirectory(), "pending-photo-queue.json"))
    {
    }

    internal PendingPhotoQueue(string queueFilePath)
    {
        _queueFilePath = queueFilePath;
    }

    public IReadOnlyList<PendingPhotoUpload> GetAll()
    {
        lock (_sync)
        {
            return LoadInternal();
        }
    }

    public IReadOnlyList<PendingPhotoUpload> GetForOwner(Guid vereinId, Guid ownerUserId)
    {
        lock (_sync)
        {
            return LoadInternal().Where(x => x.VereinId == vereinId && x.OwnerUserId == ownerUserId).ToList();
        }
    }

    public IReadOnlyList<PendingPhotoUpload> GetOpenForOwner(Guid vereinId, Guid ownerUserId)
        => GetForOwner(vereinId, ownerUserId)
            .Where(x => x.Status is PendingPhotoUploadStatus.Pending or PendingPhotoUploadStatus.Failed or PendingPhotoUploadStatus.Uploading)
            .ToList();

    public int CountOpenForOwner(Guid vereinId, Guid ownerUserId)
        => GetOpenForOwner(vereinId, ownerUserId).Count;

    public int CountLegacyForVerein(Guid vereinId)
    {
        lock (_sync)
        {
            return LoadInternal().Count(x => x.VereinId == vereinId && x.OwnerUserId == null);
        }
    }

    public PendingPhotoUpload Enqueue(PendingPhotoUpload item)
    {
        lock (_sync)
        {
            var items = LoadInternal();
            items.Add(item);
            SaveInternal(items);
            return item;
        }
    }

    public bool TryGet(Guid id, out PendingPhotoUpload? item)
    {
        lock (_sync)
        {
            var items = LoadInternal();
            item = items.FirstOrDefault(x => x.Id == id);
            return item != null;
        }
    }

    public void Update(PendingPhotoUpload item)
    {
        lock (_sync)
        {
            var items = LoadInternal();
            var index = items.FindIndex(x => x.Id == item.Id);
            if (index < 0)
            {
                items.Add(item);
            }
            else
            {
                items[index] = item;
            }

            SaveInternal(items);
        }
    }

    public bool Remove(Guid id)
    {
        lock (_sync)
        {
            var items = LoadInternal();
            var removed = items.RemoveAll(x => x.Id == id) > 0;
            if (removed)
            {
                SaveInternal(items);
            }

            return removed;
        }
    }

    public bool TryRemoveForOwner(Guid id, Guid vereinId, Guid ownerUserId, out PendingPhotoUpload? removedItem)
    {
        lock (_sync)
        {
            var items = LoadInternal();
            var index = items.FindIndex(x => x.Id == id && x.VereinId == vereinId && x.OwnerUserId == ownerUserId);
            if (index < 0)
            {
                removedItem = null;
                return false;
            }

            removedItem = items[index];
            items.RemoveAt(index);
            SaveInternal(items);
            return true;
        }
    }

    public IReadOnlyList<PendingPhotoUpload> RemoveLegacyForVerein(Guid vereinId)
    {
        lock (_sync)
        {
            var items = LoadInternal();
            var removed = items.Where(x => x.VereinId == vereinId && x.OwnerUserId == null).ToList();
            if (removed.Count > 0)
            {
                items.RemoveAll(x => x.VereinId == vereinId && x.OwnerUserId == null);
                SaveInternal(items);
            }

            return removed;
        }
    }

    private List<PendingPhotoUpload> LoadInternal()
    {
        try
        {
            var json = File.ReadAllText(_queueFilePath);
            return JsonSerializer.Deserialize<List<PendingPhotoUpload>>(json, JsonOptions)
                ?? throw new IOException("Die Foto-Warteschlange enthält keine gültige Liste.");
        }
        catch (FileNotFoundException)
        {
            return new List<PendingPhotoUpload>();
        }
        catch (DirectoryNotFoundException)
        {
            return new List<PendingPhotoUpload>();
        }
        catch (Exception ex) when (ex is JsonException or UnauthorizedAccessException)
        {
            throw new IOException("Die Foto-Warteschlange kann nicht gelesen werden; vorhandene Daten bleiben unverändert.", ex);
        }
    }

    private void SaveInternal(List<PendingPhotoUpload> items)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(_queueFilePath)!);
        // An interruption must leave either the old or the complete new queue.
        // Never truncate the active file before the replacement is fully written.
        var tempPath = _queueFilePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = new FileStream(tempPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(stream, items, JsonOptions);
                stream.Flush(flushToDisk: true);
            }
            File.Move(tempPath, _queueFilePath, overwrite: true);
        }
        finally
        {
            try { File.Delete(tempPath); }
            catch (IOException) { /* only the unused temporary file may remain */ }
            catch (UnauthorizedAccessException) { }
        }
    }
}
