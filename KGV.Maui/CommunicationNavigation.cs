using KGV.Core.Models;
using KGV.Core.Security;
using KGV.Maui.Pages;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Maui.Controls;

namespace KGV.Maui;

// The same server-owned route set drives both Shells and the custom admin flyout.
internal static class CommunicationNavigation
{
    internal static readonly (string Title, string Route, CommunicationArea Area)[] Entries =
    [
        ("Signaturen", CommunicationAreaRoutes.Signatures, CommunicationArea.Signatures),
        ("Dokumente", CommunicationAreaRoutes.Documents, CommunicationArea.Documents),
        ("Vorstand", CommunicationAreaRoutes.Board, CommunicationArea.Board),
        ("Mailausgang", CommunicationAreaRoutes.MailOutbox, CommunicationArea.MailOutbox),
        ("Versendet", CommunicationAreaRoutes.Sent, CommunicationArea.Sent),
        ("Druckausgabe", CommunicationAreaRoutes.Print, CommunicationArea.Print),
        ("Verlauf", CommunicationAreaRoutes.History, CommunicationArea.History)
    ];

    internal static FlyoutItem? CreateGroup(IServiceProvider services, UserContext? context)
    {
        var allowed = Entries.Where(entry => context?.HasCommunicationArea(entry.Area) == true).ToArray();
        if (allowed.Length == 0) return null;
        // Expose each authorized route directly in the native flyout, rather than only
        // the first child of the group. The custom admin flyout keeps its own grouping.
        var group = new FlyoutItem
        {
            Title = "Vorgänge",
            FlyoutDisplayOptions = FlyoutDisplayOptions.AsMultipleItems
        };
        foreach (var entry in allowed)
        {
            Func<Page> create = () => entry.Area == CommunicationArea.Board
                ? services.GetRequiredService<MembershipBoardReviewPage>()
                : services.GetRequiredService<KommunikationPageFactory>().Create(entry.Area);
            group.Items.Add(new ShellContent { Title = entry.Title, Route = entry.Route, ContentTemplate = new DataTemplate(create) });
        }
        return group;
    }
}
