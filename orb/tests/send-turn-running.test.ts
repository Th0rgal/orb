import { expect, it, vi } from "vitest";
import { ApiError, CORE_RESTART_GIVE_UP_MS, CORE_UNREACHABLE_DETAIL, plainErrorDetail, postWhileTurnRuns } from "../src/api";

const running = () => new ApiError(409, "REMOTE_JOB_STILL_RUNNING: mission m still owns job j on remote node 'babylon'; wait for it to finish or cancel the mission first");

it("re-posts a follow-up refused because a turn runs, until Core accepts it", async () => {
  const receipt = { id: "m1", queued: true, message_accepted: true };
  const post = vi.fn().mockRejectedValueOnce(running()).mockRejectedValueOnce(running()).mockResolvedValue(receipt);
  const sleep = vi.fn().mockResolvedValue(undefined);
  await expect(postWhileTurnRuns(post, () => false, sleep)).resolves.toBe(receipt);
  expect(post).toHaveBeenCalledTimes(3);
  expect(sleep).toHaveBeenCalledTimes(2);
});

it("still surfaces other refusals at once", async () => {
  const other = new ApiError(409, "REMOTE_RESUME_REQUIRES_REPLACEMENT: x");
  const post = vi.fn().mockRejectedValue(other);
  await expect(postWhileTurnRuns(post, () => false, async () => {})).rejects.toBe(other);
  expect(post).toHaveBeenCalledTimes(1);
});

const gateway = () => new ApiError(502, CORE_UNREACHABLE_DETAIL);

it("re-posts the same message while Core restarts and says so", async () => {
  const receipt = { id: "m1", queued: false, message_accepted: true };
  const post = vi.fn().mockRejectedValueOnce(gateway()).mockRejectedValueOnce(new ApiError(503, "")).mockResolvedValue(receipt);
  const restarting: boolean[] = [];
  await expect(postWhileTurnRuns(post, () => false, async () => {}, r => restarting.push(r))).resolves.toBe(receipt);
  expect(post).toHaveBeenCalledTimes(3);
  expect(restarting).toEqual([true, true, false]);
});

it("waits out a send Core is still settling after its restart", async () => {
  const receipt = { id: "m1", queued: true, message_accepted: true };
  const post = vi.fn().mockRejectedValueOnce(new ApiError(409, '{"error":"message_outcome_uncertain"}')).mockResolvedValue(receipt);
  await expect(postWhileTurnRuns(post, () => false, async () => {}, () => {})).resolves.toBe(receipt);
  expect(post).toHaveBeenCalledTimes(2);
});

it("gives up after about 30 s with a plain error", async () => {
  let clock = 0;
  const post = vi.fn().mockRejectedValue(gateway());
  const restarting: boolean[] = [];
  const error = await postWhileTurnRuns(post, () => false, async ms => { clock += ms; }, r => restarting.push(r), () => clock).catch(e => e);
  expect(error).toBeInstanceOf(ApiError);
  expect(error.detail).toBe(CORE_UNREACHABLE_DETAIL);
  expect(clock).toBeGreaterThanOrEqual(CORE_RESTART_GIVE_UP_MS);
  expect(clock).toBeLessThan(CORE_RESTART_GIVE_UP_MS + 5000);
  expect(restarting.at(-1)).toBe(false);
});

it("surfaces Core's own gateway refusal at once", async () => {
  const refusal = new ApiError(502, '{"error":"remote node refused the job"}');
  const post = vi.fn().mockRejectedValue(refusal);
  await expect(postWhileTurnRuns(post, () => false, async () => {}, () => {})).rejects.toBe(refusal);
  expect(post).toHaveBeenCalledTimes(1);
});

it("never shows a proxy's HTML page", () => {
  const page = "<html>\r\n<head><title>502 Bad Gateway</title></head>\r\n<body>\r\n<center><h1>502 Bad Gateway</h1></center>\r\n<hr><center>nginx/1.30.6</center>\r\n</body>\r\n</html>";
  expect(plainErrorDetail(page)).toBe(CORE_UNREACHABLE_DETAIL);
  expect(plainErrorDetail("<!DOCTYPE html><p>x</p>")).not.toMatch(/</);
  expect(plainErrorDetail('{"error":"local_run_busy"}')).toBe('{"error":"local_run_busy"}');
});

it("leaves a restart to a caller with its own retry", async () => {
  const post = vi.fn().mockRejectedValue(gateway());
  await expect(postWhileTurnRuns(post, () => false, async () => {})).rejects.toBeInstanceOf(ApiError);
  expect(post).toHaveBeenCalledTimes(1);
});

// orb-locald's answer once every edge failed for ~20 s (a Core deploy): the incident showed it raw.
const locald502 = '{"error":"upstream_unreachable","reason":"tls_failed","origin":"https://orbcore.thomas.md","tried":["https://orbcore.thomas.md","https://agent-backend.thomas.md","https://agent-backend.nico-best-pc-ever.ovh"],"attempts":12,"elapsed_ms":19000}';

it("names the configured origin, never the last edge, and keeps JSON out of the message", () => {
  const detail = plainErrorDetail(locald502);
  expect(detail).toBe("Orb is restarting or unreachable (orbcore.thomas.md, 3 routes tried, TLS failed). Please retry; your draft is kept.");
  expect(new ApiError(502, detail).message).not.toMatch(/[{}]|nico-best-pc-ever/);
  expect(plainErrorDetail('{"error":"upstream_unreachable"}')).toBe(CORE_UNREACHABLE_DETAIL);
});

it("treats orb-locald's upstream_unreachable as a Core restart and keeps the send", async () => {
  const receipt = { id: "m1", queued: false, message_accepted: true };
  const post = vi.fn().mockRejectedValueOnce(new ApiError(502, plainErrorDetail(locald502))).mockResolvedValue(receipt);
  const restarting: boolean[] = [];
  await expect(postWhileTurnRuns(post, () => false, async () => {}, r => restarting.push(r))).resolves.toBe(receipt);
  expect(restarting).toEqual([true, false]);
});

it("stops when the connection changes", async () => {
  const post = vi.fn().mockRejectedValue(running());
  await expect(postWhileTurnRuns(post, () => true, async () => {})).rejects.toThrow("Connection changed");
});
