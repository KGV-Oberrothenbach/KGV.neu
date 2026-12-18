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

    [Fact]
    public void Every_area_combination_is_exact_even_for_privileged_role_labels()
    {
        (string Code, CommunicationArea Area)[] expected =
        [
            ("signature", CommunicationArea.Signatures),
            ("documents", CommunicationArea.Documents),
            ("board", CommunicationArea.Board),
            ("mail", CommunicationArea.MailOutbox),
            ("sent", CommunicationArea.Sent),
            ("print", CommunicationArea.Print),
            ("history", CommunicationArea.History)
        ];
        Assert.Equal(Enum.GetValues<CommunicationArea>(), expected.Select(entry => entry.Area));

        foreach (var role in Enum.GetValues<UserRole>())
        {
            for (var mask = 0; mask < (1 << expected.Length); mask++)
            {
                var codes = expected.Where((_, index) => (mask & (1 << index)) != 0)
                    .Select(entry => entry.Code).Reverse().ToArray();
                var context = new UserContext(Guid.NewGuid(), role, 1,
                    PermissionFlags.CanManageCommunicationWorkflows,
                    PermissionFlags.None, PermissionFlags.None, PermissionFlags.None,
                    communicationAreas: codes);

                foreach (var (code, area) in expected)
                {
                    Assert.Equal(codes.Contains(code), context.HasCommunicationArea(area));
                    Assert.Equal(code, CommunicationAreaAccess.Code(area));
                }

                Assert.True(context.HasSameCommunicationAreas(codes.Reverse()));
                Assert.False(PermissionChecks.CanManageCommunicationWorkflows(context));

                foreach (var removed in codes)
                {
                    var remaining = codes.Where(code => code != removed).ToArray();
                    Assert.False(context.HasSameCommunicationAreas(remaining));
                    var refreshed = new UserContext(context.UserId, role, 1,
                        PermissionFlags.None, PermissionFlags.None, PermissionFlags.None,
                        PermissionFlags.None, communicationAreas: remaining);
                    foreach (var (code, area) in expected)
                        Assert.Equal(remaining.Contains(code), refreshed.HasCommunicationArea(area));
                }
            }
        }
    }

    [Fact]
    public void Invalid_snapshot_entries_fail_closed_even_with_a_valid_area()
    {
        foreach (var invalid in new[] { "Print", "print ", "", "admin", null! })
            Assert.Throws<InvalidOperationException>(() => Context("documents", invalid));

        Assert.Throws<InvalidOperationException>(() => CommunicationAreaAccess.Validate(null));
        Assert.Throws<InvalidOperationException>(() => Context("documents", "documents"));
    }
}
