using KGV.Maui.Models;
using KGV.Core.Interfaces;
using KGV.Maui.State;

namespace KGV.Maui.Services.PendingPhotos;

public sealed class PendingPhotoService
{
    private readonly PendingPhotoQueue _queue;
    private readonly IVereinskontext _vereinskontext;
    private readonly UserContextState _userContextState;

    public PendingPhotoService(PendingPhotoQueue queue, IVereinskontext vereinskontext, UserContextState userContextState)
    {
        _queue = queue;
        _vereinskontext = vereinskontext;
        _userContextState = userContextState;
    }

    public void EnsureQueueReadable() => _queue.GetAll();

    public PendingPhotoUpload SaveAndEnqueue(
        byte[] content,
        string operationType,
        string parzelle,
        string medium,
        string contentType,
        long ablesungId,
        DateTimeOffset? now = null)
    {
        if (content is not { Length: > 0 })
            throw new ArgumentException("Foto-Inhalt fehlt.", nameof(content));
        if (ablesungId <= 0)
            throw new ArgumentOutOfRangeException(nameof(ablesungId), "Foto benoetigt eine gespeicherte Ablesung.");

        var vereinId = _vereinskontext.Aktuell?.VereinId
            ?? throw new InvalidOperationException("Foto kann ohne ausgewählten Verein nicht vorgemerkt werden.");
        var ownerUserId = _userContextState.CurrentUserId
            ?? throw new InvalidOperationException("Foto kann ohne angemeldeten Benutzer nicht vorgemerkt werden.");

        EnsureQueueReadable();
        var id = Guid.NewGuid();
        var fileName = PendingPhotoFileNameFactory.Create(operationType, parzelle, medium, now);
        var filePath = PendingPhotoStorage.GetPendingFilePath($"{id:N}_{fileName}");

        File.WriteAllBytes(filePath, content);

        var item = new PendingPhotoUpload
        {
            Id = id,
            VereinId = vereinId,
            OwnerUserId = ownerUserId,
            AblesungId = ablesungId,
            OperationType = operationType,
            Parzelle = parzelle,
            Medium = medium,
            LocalFilePath = filePath,
            // Die UUID im lokalen Pfad ist ausschließlich ein technischer Cache-Schlüssel.
            // UI und Upload verwenden nur den fachlichen Namen.
            FileName = fileName,
            ContentType = string.IsNullOrWhiteSpace(contentType) ? "application/octet-stream" : contentType.Trim(),
            Status = PendingPhotoUploadStatus.Pending,
            CreatedAtUtc = DateTime.UtcNow
        };

        _queue.Enqueue(item);
        return item;
    }

    public bool TryLoadContent(PendingPhotoUpload item, out byte[]? content)
    {
        content = null;

        try
        {
            if (item == null || string.IsNullOrWhiteSpace(item.LocalFilePath) || !File.Exists(item.LocalFilePath))
                return false;

            content = File.ReadAllBytes(item.LocalFilePath);
            return content is { Length: > 0 };
        }
        catch
        {
            return false;
        }
    }

    public void MarkFailed(PendingPhotoUpload item, string? error)
    {
        item.Status = PendingPhotoUploadStatus.Failed;
        item.AttemptCount += 1;
        item.LastAttemptAtUtc = DateTime.UtcNow;
        item.LastError = string.IsNullOrWhiteSpace(error) ? null : error.Trim();
        _queue.Update(item);
    }

    public void MarkUploadedAndDeleteLocal(PendingPhotoUpload item)
    {
        item.Status = PendingPhotoUploadStatus.Uploaded;
        item.LastAttemptAtUtc = DateTime.UtcNow;
        item.LastError = null;
        _queue.Update(item);

        try
        {
            if (!string.IsNullOrWhiteSpace(item.LocalFilePath) && File.Exists(item.LocalFilePath))
                File.Delete(item.LocalFilePath);
        }
        catch
        {
        }

        _queue.Remove(item.Id);
    }

    public PendingPhotoDeleteResult DeleteOwnedPendingPhoto(Guid id, Guid vereinId, Guid ownerUserId)
    {
        if (!_queue.TryRemoveForOwner(id, vereinId, ownerUserId, out var item) || item == null)
            return PendingPhotoDeleteResult.NotOwnedOrMissing;

        try
        {
            if (!string.IsNullOrWhiteSpace(item.LocalFilePath) && File.Exists(item.LocalFilePath))
                File.Delete(item.LocalFilePath);
        }
        catch
        {
            // Der Queue-Eintrag ist bereits sicher entfernt; ein möglicher Rest wird nicht erneut hochgeladen.
        }

        return PendingPhotoDeleteResult.Deleted;
    }

    public int DeleteLegacyPendingPhotos(Guid vereinId)
    {
        var removed = _queue.RemoveLegacyForVerein(vereinId);
        foreach (var item in removed)
        {
            try
            {
                if (!string.IsNullOrWhiteSpace(item.LocalFilePath) && File.Exists(item.LocalFilePath))
                    File.Delete(item.LocalFilePath);
            }
            catch
            {
                // Alt-Daten wurden aus der Queue entfernt und werden nicht erneut hochgeladen.
            }
        }

        return removed.Count;
    }

}

public enum PendingPhotoDeleteResult
{
    Deleted,
    NotOwnedOrMissing
}
