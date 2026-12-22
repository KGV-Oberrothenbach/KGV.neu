using KGV.Maui.Models;
using KGV.Maui.Services.PendingPhotos;

namespace KGV.Tests
{
    public sealed class PendingPhotoQueueTests : IDisposable
    {
        private readonly string _directory = Path.Combine(Path.GetTempPath(), "kgv-photo-queue-" + Guid.NewGuid().ToString("N"));
        private string QueuePath => Path.Combine(_directory, "pending-photo-queue.json");

        [Theory]
        [InlineData("{")]
        [InlineData("")]
        [InlineData("null")]
        public void CorruptQueueIsNotOverwritten(string corruptJson)
        {
            Directory.CreateDirectory(_directory);
            File.WriteAllText(QueuePath, corruptJson);
            var queue = new PendingPhotoQueue(QueuePath);

            Assert.Throws<IOException>(() => queue.Enqueue(new PendingPhotoUpload { AblesungId = 42 }));
            Assert.Equal(corruptJson, File.ReadAllText(QueuePath));
        }

        [Fact]
        public void QueueSurvivesRestartAndKeepsOwnerAndReading()
        {
            var owner = Guid.NewGuid();
            var club = Guid.NewGuid();
            var item = new PendingPhotoUpload { AblesungId = 42, OwnerUserId = owner, VereinId = club };
            new PendingPhotoQueue(QueuePath).Enqueue(item);
            var queue = new PendingPhotoQueue(QueuePath);
            var saved = Assert.Single(queue.GetForOwner(club, owner));
            Assert.Equal(42L, saved.AblesungId);
            Assert.Empty(queue.GetForOwner(club, Guid.NewGuid()));

            saved.Status = PendingPhotoUploadStatus.Failed;
            queue.Update(saved);
            Assert.Equal(PendingPhotoUploadStatus.Failed, Assert.Single(new PendingPhotoQueue(QueuePath).GetAll()).Status);
            Assert.Empty(Directory.GetFiles(_directory, "*.tmp"));
        }

        public void Dispose()
        {
            if (Directory.Exists(_directory))
                Directory.Delete(_directory, recursive: true);
        }
    }
}

namespace KGV.Maui.Services.PendingPhotos
{
    // Tests use the actual queue implementation with an isolated path. MAUI storage
    // itself is not a dependency of the .NET test target.
    internal static class PendingPhotoStorage
    {
        public static string GetPendingRootDirectory() => throw new NotSupportedException();
    }
}
