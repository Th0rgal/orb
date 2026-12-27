/-
  OrbBin.SkillFrontmatter: the description in a `SKILL.md`, as Core and the desktop both list it.
-/
namespace OrbBin.SkillFrontmatter

/-- The lines of the YAML frontmatter and those after it, if the file opens with one. -/
private def splitFrontmatter? (text : String) : Option (List String × List String) :=
  match text.splitOn "\n" with
  | "---" :: rest =>
    let yaml := rest.takeWhile (· != "---")
    some (yaml, rest.drop (yaml.length + 1))
  | _ => none

/-- `text` up to the quote that closes it, with the escapes of that kind of YAML string read. -/
private def closeQuoted (quote : Char) (text : String) : String :=
  let rec go : List Char → List Char → List Char
    | '\\' :: c :: rest, acc =>
      if quote == '"' then
        go rest ((match c with | 'n' | 't' => ' ' | c => c) :: acc)
      else go (c :: rest) ('\\' :: acc)
    | '\'' :: '\'' :: rest, acc =>
      if quote == '\'' then go rest ('\'' :: acc) else go rest ('\'' :: '\'' :: acc)
    | c :: rest, acc => if c == quote then acc.reverse else go rest (c :: acc)
    | [], acc => acc.reverse
  String.ofList (go text.toList [])

/-- Whether `value` only says how the indented lines below it are to be read: `>`, `|-`, `>2+`. -/
private def isBlockHeader (value : String) : Bool :=
  (value.startsWith ">" || value.startsWith "|") &&
    (value.drop 1).toString.toList.all (fun c => c == '+' || c == '-' || c.isDigit)

/-- The value of the top-level `key`, on one line. A long one is written over several lines, with or
    without `>` or `|` after the key. -/
def yamlValue? (yaml : List String) (key : String) : Option String :=
  match yaml.dropWhile (fun line => !line.startsWith s!"{key}:") with
  | [] => none
  | line :: rest =>
    let first := (line.drop (key.length + 1)).trimAscii.toString
    let more := (rest.takeWhile fun l => l.startsWith " " || l.startsWith "\t" || l.trimAscii.isEmpty).map
      (·.trimAscii.toString)
    let parts := (if isBlockHeader first then more else first :: more).filter (!·.isEmpty)
    let value := String.intercalate " " parts
    let value :=
      if isBlockHeader first then value
      else if value.startsWith "\"" then closeQuoted '"' (value.drop 1).toString
      else if value.startsWith "'" then closeQuoted '\'' (value.drop 1).toString
      else value
    let value := value.trimAscii.toString
    if value.isEmpty then none else some value

/-- The frontmatter's `description`, else the first paragraph (≤220 chars). -/
def skillDescription (content : String) : Option String :=
  let text := (content.replace "\r\n" "\n").replace "\uFEFF" ""
  let paragraph (body : String) : Option String :=
    let p := ((body.trimAscii.toString.splitOn "\n\n").headD "").trimAscii.toString
    if p.isEmpty then none else some (p.take 220).toString
  match splitFrontmatter? text with
  | some (yaml, body) =>
    (yamlValue? yaml "description").orElse fun _ => paragraph (String.intercalate "\n" body)
  | none => paragraph text

#guard skillDescription "---\nname: a\ndescription: >-\n  Reads PDFs.\n\n  Use for forms.\nversion: 1\n---\nBody" ==
  some "Reads PDFs. Use for forms."
#guard skillDescription "---\ndescription: |2+\n    Two\n    lines\n---\n" == some "Two lines"
#guard skillDescription "---\ndescription: Reads PDFs when\n  the user asks\n---\n" == some "Reads PDFs when the user asks"
#guard skillDescription "---\ndescription: \"Say \\\"hi\\\"\n  twice\" # note\n---\n" == some "Say \"hi\" twice"
#guard skillDescription "---\ndescription: 'It''s one'\n---\n" == some "It's one"
#guard skillDescription "---\r\ndescription: Fixes #12: > all\r\n---\r\nBody" == some "Fixes #12: > all"
#guard skillDescription "---\nname: a\ndescription:\n---\n\nFirst\nparagraph.\n\nSecond." == some "First\nparagraph."
#guard skillDescription "No frontmatter.\n\nMore." == some "No frontmatter."
#guard skillDescription "---\nname: a\n---\n" == none

end OrbBin.SkillFrontmatter
