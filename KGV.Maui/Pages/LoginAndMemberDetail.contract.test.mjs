import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const login = readFileSync(new URL("LoginPage.xaml.cs", import.meta.url), "utf8");
const member = readFileSync(new URL("MemberDetailPage.cs", import.meta.url), "utf8");

test("biometric login starts automatically once and leaves normal login available on cancel", () => {
  assert.match(login, /Loaded \+= async \(_, _\) => await StartBiometricLoginIfAvailableAsync\(\)/);
  assert.match(login, /_biometricAutoAttempted \|\| _biometricPromptStarted/);
  assert.match(login, /AuthenticateAsync\("Biometrische Anmeldung"\)/);
  assert.doesNotMatch(login, /_biometricSessionStore\.Clear\(\)/);
  assert.match(login, /await _authService\.LockSessionAsync\(\)/);
  assert.doesNotMatch(login, /Mit Biometrie anmelden/);
});

test("member master data is mapped before optional integrations", () => {
  assert.match(member, /var memberDto = MapMember\(member\);[\s\S]*?LoadOptionalMemberDetailsAsync\(member, memberDto\)/);
  assert.match(member, /Optionale Mitgliedsdetaildaten konnten nicht geladen werden/);
  assert.match(member, /catch \(Exception ex\)[\s\S]*?Die Stammdaten konnten nicht geladen werden/);
});

test("membership-application lookup failures cannot enable a duplicate application", () => {
  assert.match(member, /_mitgliedsantragPruefungFehlgeschlagen = true/);
  assert.match(member, /&& !_mitgliedsantragPruefungFehlgeschlagen/);
  assert.match(member, /Erstellung ist vorsorglich gesperrt/);
  assert.match(member, /await LoadOptionalMemberDetailsAsync\(member, memberDto\);[\s\S]*?UpdateFormActions\(memberDto\);/);
});

test("member administration uses effective permissions rather than the administrative role base", () => {
  assert.match(member, /var canManageUsers = PermissionChecks\.CanReadUsers\(_userContextState\.CurrentUserContext\) && PermissionChecks\.CanManageUsers\(_userContextState\.CurrentUserContext\)/);
  assert.match(member, /var currentUserContext = _userContextState\.CurrentUserContext;\s*var canSave = _isCreateMode\s*\? PermissionChecks\.CanCreateMitglied\(currentUserContext\)\s*:\s*PermissionChecks\.CanEditAllMembers\(currentUserContext\);\s*if \(!canSave\)\s*\{[\s\S]*?return;\s*\}/);
  assert.match(member, /if \(!PermissionChecks\.CanReadUsers\(_userContextState\.CurrentUserContext\) \|\| !PermissionChecks\.CanManageUsers\(_userContextState\.CurrentUserContext\)\)/);
  assert.doesNotMatch(member, /_userContextState\.CurrentUserContext\?\.Role is UserRole\.Admin or UserRole\.Vorstand/);
  assert.doesNotMatch(member, /currentUserContext\?\.Role is UserRole\.Admin or UserRole\.Vorstand/);
});
