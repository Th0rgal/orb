import LeanSys.Auth

namespace OrbCore.ProviderUsageAndLogin

structure CliAuthFileInfo where
  fileName    : String
  fullPath    : String
  authType    : String
  email       : String
  accessToken : String
  accountId   : String
  prefixId    : String
  disabled    : Bool
  mtimeSec    : UInt64
  nativeOnly : Bool := false
  fingerprint : UInt64 := 0
  deviceToken : String := ""
  sandboxedProviderId : String := ""
  deriving Repr, Inhabited

def authTypeToProviderType (authType : String) : String :=
  match authType.toLower with
  | "codex" => "openai"
  | "claude" => "anthropic"
  | "meta" => "muse-code"
  | other => other

def providerTypeMatchesAuthType (provType authType : String) : Bool :=
  match provType.toLower, authType.toLower with
  | "anthropic", "claude" | "anthropic", "anthropic" => true
  | "openai", "codex" | "openai", "openai" => true
  | "antigravity", "antigravity" => true
  | "kimi", "kimi" => true
  | "xai", "xai" => true
  | "muse-code", "meta" | "muse-code", "muse-code" => true
  | p, a => !p.isEmpty && p == a

private def idWithoutHyphens (id : String) : String :=
  String.ofList (id.toList.filter (· != '-'))

/-- An unmatched login keeps the same identifier when another login joins,
departs, refreshes, or changes its display label. -/
private def fileDigest (file : String) := LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes file.toUTF8)

def fileAccountId (provider file : String) : String := s!"cliproxyapi:{provider}:{fileDigest file}"

def authFileMatchesRowId (f : CliAuthFileInfo) (id : String) (member : Bool := false) : Bool :=
  !id.isEmpty && (
    let fileId := fileAccountId (authTypeToProviderType f.authType) f.fileName
    if member then f.prefixId == id || f.sandboxedProviderId == id || id == fileId else
      f.prefixId == id || f.sandboxedProviderId == id || f.accountId == id || id == fileId ||
      (!f.authType.isEmpty && f.prefixId == s!"orb-{f.authType}-{idWithoutHyphens id}") ||
      (!f.authType.isEmpty && f.fileName == s!"{f.authType}-sandboxed-{id}.json"))

/-- Sidecar model namespace for an OAuth file that originally had no prefix. -/
def vpnModelPrefix (file : String) : String := "orb-vpn-" ++ fileDigest file

def isUuidLike (s : String) : Bool :=
  s.length == 36 && (s.splitOn "-").length == 5

/-- True when an auth file carries a strong explicit per-row owner binding (`sandboxed_provider_id`,
    `orb-<type>-<id>` prefix, or UUID prefix) belonging to a different account row than `account`.
    Never bypassed even when `own.isEmpty` (`PROV09`). -/
def fileExplicitlyOwnedByOtherId (f : CliAuthFileInfo) (account : String) : Bool :=
  let spId := f.sandboxedProviderId.trimAscii.toString
  let pfx := f.prefixId.trimAscii.toString
  let orbPfx := if f.authType.isEmpty then "" else s!"orb-{f.authType}-{idWithoutHyphens account}"
  let sandboxedPfx := if f.authType.isEmpty then "" else s!"{f.authType}-sandboxed-"
  let sandboxedSelf := if f.authType.isEmpty then "" else s!"{f.authType}-sandboxed-{account}.json"
  (!spId.isEmpty && spId != account) ||
  (!f.authType.isEmpty && pfx.startsWith s!"orb-{f.authType}-" && pfx != orbPfx) ||
  (isUuidLike pfx && pfx != account) ||
  (!sandboxedPfx.isEmpty && f.fileName.startsWith sandboxedPfx && f.fileName.endsWith ".json" && f.fileName != sandboxedSelf)

/-- True when an auth file carries an explicit per-row owner prefix or `sandboxed_provider_id`
    that belongs to a different account row than `account`. Unprefixed shared files and generic
    `cliproxyapi:<provider>` / `orb-vpn-<hash>` files are not owned by another row. -/
def fileOwnedByOtherRow (f : CliAuthFileInfo) (account : String) : Bool :=
  let spId := f.sandboxedProviderId.trimAscii.toString
  let pfx := f.prefixId.trimAscii.toString
  let provType := authTypeToProviderType f.authType
  let genericPfx := s!"cliproxyapi:{provType}"
  let orbPfx := if f.authType.isEmpty then "" else s!"orb-{f.authType}-{idWithoutHyphens account}"
  let vpnPfx := vpnModelPrefix f.fileName
  let sandboxedPfx := if f.authType.isEmpty then "" else s!"{f.authType}-sandboxed-"
  let sandboxedSelf := if f.authType.isEmpty then "" else s!"{f.authType}-sandboxed-{account}.json"
  (!spId.isEmpty && spId != account) ||
  (!pfx.isEmpty && pfx != account && pfx != genericPfx && pfx != orbPfx && pfx != vpnPfx) ||
  (!sandboxedPfx.isEmpty && f.fileName.startsWith sandboxedPfx && f.fileName.endsWith ".json" && f.fileName != sandboxedSelf)

/-- Explicit metadata must resolve uniquely. In particular a stale filename
or conflicting identity hints must never select the first login of the type. -/
def matchCredential? (files : Array CliAuthFileInfo) (account : String) (member : Bool)
    (file refreshFile linkedId email : String) (legacySingleton : Bool)
    (allowStaleFileEmailFallback : Bool := false) : Option CliAuthFileInfo := Id.run do
  if account.isEmpty then return none
  let own := files.filter (fun f => authFileMatchesRowId f account member)
  let emailCompatible (exact : Bool) (f : CliAuthFileInfo) : Bool :=
    if email.isEmpty then true
    else if exact then f.email.isEmpty || f.email.toLower == email.toLower
    else !f.email.isEmpty && f.email.toLower == email.toLower
  if member then
    -- Member rows only ever resolve their explicit SQLite `cli_proxy_auth_file` (when not
    -- claimed by another row's prefix/sandboxed_provider_id/`{authType}-sandboxed-{id}.json`)
    -- or their own row-id match; legacy `refreshFile`, email, and singleton fallbacks remain disabled.
    let mut possible : Array CliAuthFileInfo :=
      if !file.isEmpty then
        files.filter (fun f => f.fileName == file && !fileOwnedByOtherRow f account && !fileExplicitlyOwnedByOtherId f account)
      else
        own
    possible := possible.filter (emailCompatible true)
    if possible.size == 1 then return possible[0]? else return none
  let named := if !file.isEmpty then file else if refreshFile.endsWith ".json" then refreshFile else ""
  let mut possible : Array CliAuthFileInfo := #[]
  let mut exactIdentity := false
  if !named.isEmpty then
    let byName := files.filter (fun f =>
      f.fileName == named &&
      !fileExplicitlyOwnedByOtherId f account &&
      (own.isEmpty || !fileOwnedByOtherRow f account))
    if !byName.isEmpty then
      possible := byName
      exactIdentity := true
    else if (legacySingleton || allowStaleFileEmailFallback) && own.isEmpty && !email.isEmpty && !files.any (fun f => f.fileName == named) then
      possible := files
      exactIdentity := false
    else
      return none
  else if !own.isEmpty then
    possible := own
    exactIdentity := true
  else if !linkedId.isEmpty then
    possible := files.filter (fun f => authFileMatchesRowId f linkedId false)
    exactIdentity := true
  else if !email.isEmpty || legacySingleton then
    possible := files
    exactIdentity := false
  else
    return none
  if !linkedId.isEmpty && file.isEmpty then
    possible := possible.filter (fun f => authFileMatchesRowId f linkedId false)
  possible := possible.filter (emailCompatible exactIdentity)
  if possible.size == 1 then return possible[0]? else return none

end OrbCore.ProviderUsageAndLogin
