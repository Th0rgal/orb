import { ApiError } from "./api";
import { unavailableReason, type FileSource, type FileRef, type createFileClient } from "./fileResources";

// ApiError.detail retains the entire Core jsonErr response body.
function sourceChanged(detail: string) {
  if (detail === "File source changed") return true;
  try { return JSON.parse(detail)?.error === "File source changed"; }
  catch { return false; }
}

function lookupFailure(error: unknown) {
  if (error instanceof ApiError && error.status === 410)
    return new Error("The machine no longer keeps this session's workspace.");
  return (error instanceof ApiError && error.status === 409 && sourceChanged(error.detail)) ||
    (error instanceof Error && error.message.startsWith("Workspace changed."))
    ? new Error("Workspace changed. Reopen this mission before reading files.")
    : new Error("Could not check the workspace. Check the connection and retry.");
}

/** A failed source cannot establish that the named file is missing. Other
 * sources in the same scope may still have a valid match. */
export async function resolveBatch(
  c: ReturnType<typeof createFileClient>,
  ensureRoots: () => Promise<FileSource[]>,
  mission: boolean,
  paths: string[],
): Promise<(path: string) => FileRef[] | Error> {
  try {
    const roots = await ensureRoots();
    const all = new Map<string, FileRef[]>();
    const failures = new Map<string, Error>();
    const workspace = roots.find(s => s.id === "local" || s.id === "workspace" || s.id === "unavailable");
    const unavailable = workspace && !workspace.available ? new Error(unavailableReason(workspace.id, workspace))
      : mission && !workspace ? new Error("Mission workspace not available yet.") : undefined;
    for (let i = 0; i < paths.length; i += 64) {
      const batch = paths.slice(i, i + 64);
      await Promise.all(
        roots
          .filter((s) => s.available)
          .map(async (root) => {
            try {
              const reply = await c.call(root.id, {
                action: "resolve",
                paths: batch,
              });
              // A valid miss still has a row for each requested reference.
              if (reply.results?.length !== batch.length) throw new Error("Incomplete file lookup");
              for (const r of reply.results)
                all.set(r.reference, [
                  ...(all.get(r.reference) ?? []),
                  ...r.matches.map((m) => ({ ...m, source: m.source ?? root.id })),
                ]);
            } catch (e) {
              const failure = lookupFailure(e);
              for (const path of batch)
                if (root === workspace || !failures.has(path)) failures.set(path, failure);
            }
          }),
      );
    }
    return path => {
      const matches = all.get(path);
      return matches?.length ? matches : unavailable ?? failures.get(path) ?? [];
    };
  } catch (e) {
    const failure = lookupFailure(e);
    return () => failure;
  }
}
