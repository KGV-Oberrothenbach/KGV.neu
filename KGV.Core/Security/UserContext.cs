using System;
using System.Collections.Generic;
using KGV.Core.Models;

namespace KGV.Core.Security
{
    public sealed class UserContext
    {
        public Guid UserId { get; }
        public UserRole Role { get; }
        public long? MitgliedId { get; }
        public PermissionFlags Permissions { get; }
        public PermissionFlags BasePermissions { get; }
        public PermissionFlags GrantedPermissions { get; }
        public PermissionFlags RevokedPermissions { get; }
        private readonly HashSet<string> _grantedFachrechte;
        private readonly HashSet<string> _communicationAreas;
        public UserContext(Guid userId, UserRole role, long? mitgliedId, PermissionFlags permissions, PermissionFlags basePermissions, PermissionFlags grantedPermissions, PermissionFlags revokedPermissions, IEnumerable<string>? grantedFachrechte = null, IEnumerable<string>? communicationAreas = null)
        {
            UserId = userId;
            Role = role;
            MitgliedId = mitgliedId;
            Permissions = permissions;
            BasePermissions = basePermissions;
            GrantedPermissions = grantedPermissions;
            RevokedPermissions = revokedPermissions;
            _grantedFachrechte = new HashSet<string>(grantedFachrechte ?? Array.Empty<string>(), StringComparer.Ordinal);
            _communicationAreas = new HashSet<string>(CommunicationAreaAccess.Validate(communicationAreas ?? Array.Empty<string>()), StringComparer.Ordinal);
        }

        public bool Has(PermissionFlags permission) => (Permissions & permission) == permission;
        public bool HasFachrecht(string code) => !string.IsNullOrWhiteSpace(code) && _grantedFachrechte.Contains(code);

        public bool HasCommunicationArea(CommunicationArea area) => _communicationAreas.Contains(CommunicationAreaAccess.Code(area));
        public bool HasSameCommunicationAreas(IEnumerable<string> areas) => _communicationAreas.SetEquals(CommunicationAreaAccess.Validate(areas));

        public override string ToString()
        {
            return $"{UserId} | {UserRoles.ToStorageValue(Role)} | MitgliedId={(MitgliedId.HasValue ? MitgliedId.Value.ToString() : "<null>")} | Effective={Permissions} | Base={BasePermissions} | Grants={GrantedPermissions} | Revocations={RevokedPermissions}";
        }
    }
}
