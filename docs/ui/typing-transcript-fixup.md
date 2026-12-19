# Transcript cache lifecycle and invalidation

This contract covers the native transcript cache in
`lean/OrbDesktop/OrbDesktop/{Main,TranscriptReuse,RepaintCheck,Spec/StreamDamage}.lean`.

## Human Spec Card

- Font identity: a reused FreeType face address with a different stable `fontId`
  invalidates both the assembly and completed-turn rows for each of the five
  fonts. The desktop short-label resolved-run cache must use that identity too.
  Its byte-indexed HarfBuzz runs use producer 1, distinct from Kit scalar runs.
  It now uses LeanUI's existing bounded lookup/insert API, avoiding a second
  eviction implementation with incomplete font identity. The repaint regression
  exercises two full cache generations and verifies both maps are bounded, old
  labels are evicted, the UTF-8 boundary label is retained with the right font ID,
  and oversized inputs change neither resolved nor shaping-cache keys.
- Lifetime: retain rows only for an open live mission in transcript or split
  view. On the next render after leaving/closing/disconnecting, release that
  session's rows, prefix/line caches and assembled key (including its text list).
  Another runtime's non-transcript render must preserve the owner's retained
  transcript, including through the legacy plain-stream path. Full repaint
  alone is not a lifecycle exit.
- Atlas: never publish a working set or assembled rows if the generation at
  the end of row shaping differs from the generation observed at its start.
  Discard the cache; never rewrite the key to a new generation over old UVs.
- Plain stream reuse requires the same session, atlas generation, theme,
  scale, width, full text style, primary font ID and face. Check both exact
  non-live text after an ID change and a growing prefix after a face change.
  Discard the entry on navigation or generation mismatch. Returning to a
  live transcript must reshape all 1000 completed turns.
- Hard-ended editor runs can use the resolved cache through 512 UTF-8 bytes.
  At most 32 entries over 128 bytes are retained across both generations.
  Promotion removes the previous reference. Once full, a long miss is
  shaped without insertion until capacity becomes available. The limit
  applies to runs ending at a newline, including edits before that newline.
  Growing tails and ordinary labels retain the 128-byte admission limit.
  ASCII clusters already index scalars. Other editor runs map each byte to
  the corresponding scalar before adding the editor offset.
- Positive traces: warm 1000 turns, edit the composer (reuse); switch to split
  view (retain turns); perform an active forced full repaint (preserve cache).
- Evidence: pure key/lifecycle `#guard`s and the existing composer projection
  theorem are kernel checks. Native `typingTranscriptSelfTest` checks real cache
  work and framebuffer/hit/focus/scroll parity for the lifecycle/font/stream
  traces. The short-label regression requires new glyph raster misses for a
  new ID with the same live face pointer.
- Atlas evidence boundary: in the pinned `LeanUI/Text.lean`, only `resetAll`
  increments `generation`; shaping/raster insertion grows pages without resetting
  them. A real 16x16-page shaping test must grow multiple pages with unchanged
  generation. A forced generation change at the production cache-finalization
  boundary must discard a real nonempty working set, prefix/line caches and
  assembly. This is a cache-publication guard, not a proof of arbitrary future
  shapers resetting safely within a frame. The current shaper never does that.
- Outside scope: renderer/font/driver correctness and constant-space storage
  while an arbitrarily large live history remains open. Retention and key
  comparisons remain proportional to that history.

## Timing scope

The original benchmark data describes the revision measured. The expanded
regression harness performs additional checks outside the timed edit loop.
When `LEANUI_STATS` is enabled, widget timings cover shaping the root tree,
converting it to layout nodes and computing layout, and lowering the root
scene. Transcript preparation and separate overlays contribute to the total
view duration only.
