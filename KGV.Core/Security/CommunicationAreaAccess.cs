using System;
using System.Collections.Generic;
using System.Linq;
using KGV.Core.Models;

namespace KGV.Core.Security;

public static class CommunicationAreaAccess
{
    public static string Code(CommunicationArea area) => area switch
    {
        CommunicationArea.Signatures => "signature",
        CommunicationArea.Documents => "documents",
        CommunicationArea.Board => "board",
        CommunicationArea.MailOutbox => "mail",
        CommunicationArea.Sent => "sent",
        CommunicationArea.Print => "print",
        CommunicationArea.History => "history",
        _ => throw new ArgumentOutOfRangeException(nameof(area))
    };

    public static string[] Validate(IEnumerable<string>? raw)
    {
        if (raw is null) throw new InvalidOperationException("Vorgangsberechtigungen fehlen.");
        var values = raw.ToArray();
        var known = Enum.GetValues<CommunicationArea>().Select(Code).ToHashSet(StringComparer.Ordinal);
        if (values.Any(value => !known.Contains(value)) || values.Distinct(StringComparer.Ordinal).Count() != values.Length)
            throw new InvalidOperationException("Ungültige Vorgangsberechtigungen.");
        return values;
    }
}
