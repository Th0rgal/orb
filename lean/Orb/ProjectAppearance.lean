namespace Orb.ProjectAppearance

private def colors : List (String × Nat) :=
  [("blue", 0x8aaed4), ("green", 0x94b89a), ("amber", 0xc5aa70),
   ("rose", 0xcb929f), ("purple", 0xad9acb)]

private def lightColors : List (String × Nat) :=
  [("blue", 0x2b66c9), ("green", 0x1e7a45), ("amber", 0x8a6508),
   ("rose", 0xbd334a), ("purple", 0x6e4ec4)]

private def hex (rgb : Nat) : String :=
  "#" ++ String.ofList (Nat.toDigits 16 rgb)

def name? (raw : String) : Option String :=
  let clean := raw.trimAscii.toString.toLower
  (colors.zip lightColors).findSome? fun ((name, dark), (_, light)) =>
    if clean == name || clean == hex dark || clean == hex light then some name else none

/-- Core stores a palette name. Older desktop snapshots contain the CSS color. -/
def rgbForTheme? (light : Bool) (raw : String) : Option Nat := do
  let n ← name? raw
  ((if light then lightColors else colors).find? (·.1 == n)).map Prod.snd

def rgb? (raw : String) : Option Nat :=
  rgbForTheme? false raw

def adaptRgba (light : Bool) (rgba : UInt32) : UInt32 :=
  let rgb := rgba.toNat / 256
  let alpha := rgba.toNat % 256
  match (colors.zip lightColors).find? fun ((_, d), (_, l)) => rgb == d || rgb == l with
  | some ((_, d), (_, l)) => ((if light then l else d) * 256 + alpha).toUInt32
  | none => rgba

def css (raw : String) : String := ((rgb? raw).map hex).getD ""

#guard css "Blue" == "#8aaed4" && css "#AD9ACB" == "#ad9acb" && css "#1e7a45" == "#94b89a" && css "unknown" == ""
#guard rgbForTheme? true "Green" == some 0x1e7a45 && rgbForTheme? false "Green" == some 0x94b89a
#guard adaptRgba true 0x94b89aff == 0x1e7a45ff && adaptRgba false 0x1e7a45ff == 0x94b89aff

end Orb.ProjectAppearance
