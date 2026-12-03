using KGV.Core.Models;
using KGV.Core.Security;

namespace KGV.Tests;

public sealed class CommunicationNavigationAccessTests
{
    private static UserContext Context(params string[] areas) => new(Guid.NewGuid(), UserRole.User, 1,
        PermissionFlags.None, PermissionFlags.None, PermissionFlags.None, PermissionFlags.None, communicationAreas: areas);

    [Fact]
    public void Empty_and_specialist_area_sets_are_exact()
    {
        Assert.All(Enum.GetValues<CommunicationArea>(), area => Assert.False(Context().HasCommunicationArea(area)));
        var print = Context("print");
        Assert.All(Enum.GetValues<CommunicationArea>(), area => Assert.Equal(area == CommunicationArea.Print, print.HasCommunicationArea(area)));
        var mail = Context("mail", "sent");
        Assert.True(mail.HasCommunicationArea(CommunicationArea.MailOutbox));
        Assert.True(mail.HasCommunicationArea(CommunicationArea.Sent));
        Assert.False(mail.HasCommunicationArea(CommunicationArea.Board));
        Assert.True(mail.HasSameCommunicationAreas(new[] { "sent", "mail" }));
        Assert.False(mail.HasSameCommunicationAreas(new[] { "mail" }));
        Assert.False(PermissionChecks.CanManageCommunicationWorkflows(mail));
    }

    [Fact]
    public void Malformed_server_area_sets_fail_closed()
    {
        Assert.Throws<InvalidOperationException>(() => Context("admin"));
        Assert.Throws<InvalidOperationException>(() => Context("print", "print"));
    }
}
