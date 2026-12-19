import { afterEach, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import { Composer } from "../src/composer/Composer";
import { FileReferenceContext } from "../src/fileReferenceContext";
import { createQueuedEdit } from "../src/queuedEdit";
import { imagePrompt, type DraftImage } from "../src/imageAttachments";
import { RemoteQueue, type RemoteQueueHandle } from "../src/RemoteQueue";

const backend = vi.hoisted(() => ({ list: vi.fn(), api: vi.fn(), capture: vi.fn() }));
vi.mock("../src/mission/remoteSendJournal", () => ({
  captureQueueRetirement: backend.capture,
  queueSettlementNotifier: () => undefined,
}));
vi.mock("../src/api", async (orig) => {
  const actual = await orig<typeof import("../src/api")>();
  return {
    ...actual,
    listQueuedMessages: backend.list,
    api: backend.api,
    editQueuedMessage: (id: string, content: string, expectedRevision?: number) => backend.api(
      `/api/control/queue/${encodeURIComponent(id)}`,
      {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(expectedRevision !== undefined ? { content, expected_revision: expectedRevision } : { content }),
      },
    ),
    connectionVersion: () => 1,
    isConnected: () => false,
    getApiUrl: () => "https://orb.test",
  };
});

afterEach(() => {
  cleanup();
  vi.resetAllMocks();
});

it("keeps existing images visible over the edit box and numbers newly pasted images sequentially when editing a queued message", async () => {
  const queuedContent =
    "Inspect [Image #1] and [Image #2]\n\n[Image #1] [Uploaded: /uploads/first.png]\n\n[Image #2] [Uploaded: /uploads/second.png]";
  backend.list.mockResolvedValue([{ id: "q1", content: queuedContent, source: "remote-queue" }]);
  backend.api.mockResolvedValue({ ok: true });

  const previews: Record<string, string> = {
    "/uploads/first.png": "data:image/png;base64,Zmlyc3Q=",
    "/uploads/second.png": "data:image/png;base64,c2Vjb25k",
  };
  const loadImage = vi.fn(async (path: string) => previews[path] ?? null);
  const savedPayloads: Array<{ text: string; images: DraftImage[] }> = [];

  let queueHandle!: RemoteQueueHandle;
  render(() => {
    const [revision, setRevision] = createSignal<{ text: string; append?: boolean; images?: DraftImage[] }>();
    const queuedEdit = createQueuedEdit({
      setRevision: (rev) => setRevision(rev),
      onError: () => {},
    });
    return (
      <FileReferenceContext.Provider value={{ loadImage, resolve: async () => [], open: () => {}, search: () => {} }}>
        <RemoteQueue
          mission="m1"
          ref={(h) => { queueHandle = h; }}
          editing={queuedEdit.editing()}
          editDisabled={queuedEdit.sendBusy()}
          onEdit={(row) => void queuedEdit.start(row)}
          onRows={() => {}}
          onCancel={() => {}}
        />
        <Composer
          scope="m:m1"
          placeholder="Send follow-up"
          busy
          picker={false}
          revision={revision()}
          editingQueued={queuedEdit.composerEdit()}
          onDraft={(text, _hasAttach, images) => queuedEdit.trackDraft(text, images)}
          onSendBusy={queuedEdit.setSendBusy}
          onSend={async (text, images) => {
            savedPayloads.push({ text, images });
            const id = queuedEdit.editing();
            if (!id) return true;
            const paths = images.map((img, i) => img.uploadedPath ?? `/uploads/new-${i + 1}.png`);
            const staged = imagePrompt(text, paths, images);
            const revert = queuedEdit.finish(false);
            const res = await queueHandle.editInPlace(id, staged);
            if (res === "failed") {
              revert(text, images);
              return false;
            }
            return true;
          }}
        />
      </FileReferenceContext.Provider>
    );
  });

  // Queue row shows clean text without raw [Uploaded: ...] paths.
  await screen.findByText("Inspect [Image #1] and [Image #2]");
  expect(document.body.textContent).not.toContain("/uploads/first.png");

  // Enter Edit Queued mode.
  await fireEvent.click(screen.getByRole("button", { name: "Edit queued message: Inspect [Image #1] and [Image #2]" }));

  const input = screen.getByPlaceholderText(/Send follow-up/) as HTMLTextAreaElement;
  await waitFor(() => expect(input.value).toBe("Inspect [Image #1] and [Image #2]"));

  // Both existing images appear over the edit box with their original #1 and #2 badges.
  await waitFor(() => {
    expect(screen.getByAltText("Image #1").getAttribute("src")).toBe(previews["/uploads/first.png"]);
    expect(screen.getByAltText("Image #2").getAttribute("src")).toBe(previews["/uploads/second.png"]);
  });
  expect(Array.from(document.querySelectorAll(".composer-image-reference")).map((el) => el.textContent)).toEqual(["#1", "#2"]);

  // Paste a 3rd image into the edit box: it must become [Image #3], NOT [Image #1], and keep #1/#2 visible.
  input.setSelectionRange(input.value.length, input.value.length);
  const thirdFile = new File(["third"], "third.png", { type: "image/png" });
  const paste = new Event("paste", { bubbles: true, cancelable: true }) as ClipboardEvent;
  Object.defineProperty(paste, "clipboardData", {
    value: {
      files: [thirdFile],
      getData: () => "",
    },
  });
  input.dispatchEvent(paste);

  await waitFor(() => {
    expect(input.value).toBe("Inspect [Image #1] and [Image #2][Image #3]");
    expect(Array.from(document.querySelectorAll(".composer-image-reference")).map((el) => el.textContent)).toEqual(["#1", "#2", "#3"]);
  });

  // Save the edited queued message in-place: preserves #1/#2 uploaded paths and adds #3.
  fireEvent.keyDown(input, { key: "Enter" });
  await waitFor(() => expect(savedPayloads).toHaveLength(1));
  expect(savedPayloads[0].images.map((img) => ({ ref: img.reference, uploadedPath: img.uploadedPath }))).toEqual([
    { ref: 1, uploadedPath: "/uploads/first.png" },
    { ref: 2, uploadedPath: "/uploads/second.png" },
    { ref: 3, uploadedPath: undefined },
  ]);
  expect(backend.api).toHaveBeenCalledWith(
    "/api/control/queue/q1",
    expect.objectContaining({
      method: "PATCH",
      body: JSON.stringify({
        content:
          "Inspect [Image #1] and [Image #2][Image #3]\n\n[Image #1] [Uploaded: /uploads/first.png]\n\n[Image #2] [Uploaded: /uploads/second.png]\n\n[Image #3] [Uploaded: /uploads/new-3.png]",
      }),
    }),
  );
});

it("restores pre-edit draft images on Escape cancel and removes existing image tokens via the thumbnail close button", async () => {
  const queuedContent =
    "Check [Image #1] and [Image #2]\n\n[Image #1] [Uploaded: /uploads/a.png]\n\n[Image #2] [Uploaded: /uploads/b.png]";
  backend.list.mockResolvedValue([{ id: "q2", content: queuedContent, source: "remote-queue" }]);

  const loadImage = vi.fn(async (path: string) => `data:image/png;base64,${btoa(path)}`);
  render(() => {
    const [revision, setRevision] = createSignal<{ text: string; append?: boolean; images?: DraftImage[] }>();
    const queuedEdit = createQueuedEdit({
      setRevision: (rev) => setRevision(rev),
      onError: () => {},
    });
    return (
      <FileReferenceContext.Provider value={{ loadImage, resolve: async () => [], open: () => {}, search: () => {} }}>
        <RemoteQueue
          mission="m2"
          editing={queuedEdit.editing()}
          editDisabled={queuedEdit.sendBusy()}
          onEdit={(row) => void queuedEdit.start(row)}
          onRows={() => {}}
          onCancel={() => {}}
        />
        <Composer
          scope="m:m2"
          placeholder="Send follow-up"
          busy
          picker={false}
          revision={revision()}
          editingQueued={queuedEdit.composerEdit()}
          onDraft={(text, _hasAttach, images) => queuedEdit.trackDraft(text, images)}
          onSendBusy={queuedEdit.setSendBusy}
          onSend={() => true}
        />
      </FileReferenceContext.Provider>
    );
  });

  await screen.findByText("Check [Image #1] and [Image #2]");
  const input = screen.getByPlaceholderText(/Send follow-up/) as HTMLTextAreaElement;

  // Draft a message with an image before entering Edit Queued mode.
  fireEvent.input(input, { target: { value: "Unsent draft " } });
  input.setSelectionRange(input.value.length, input.value.length);
  const draftPaste = new Event("paste", { bubbles: true, cancelable: true }) as ClipboardEvent;
  Object.defineProperty(draftPaste, "clipboardData", {
    value: { files: [new File(["draft"], "draft.png", { type: "image/png" })], getData: () => "" },
  });
  input.dispatchEvent(draftPaste);
  await waitFor(() => expect(input.value).toBe("Unsent draft [Image #1]"));
  expect(document.querySelectorAll(".composer-image")).toHaveLength(1);

  // Edit the queued row: switches to its 2 images, removes #1, then cancels with Escape.
  await fireEvent.click(screen.getByRole("button", { name: "Edit queued message: Check [Image #1] and [Image #2]" }));
  await waitFor(() => expect(document.querySelectorAll(".composer-image")).toHaveLength(2));
  await fireEvent.click(screen.getAllByRole("button", { name: "Remove image" })[0]);
  await waitFor(() => {
    expect(input.value).toBe("Check  and [Image #2]");
    expect(Array.from(document.querySelectorAll(".composer-image-reference")).map((el) => el.textContent)).toEqual(["#2"]);
  });

  // Cancelling restores the pre-edit draft text and its image thumbnail.
  fireEvent.keyDown(window, { key: "Escape" });
  await waitFor(() => {
    expect(input.value).toBe("Unsent draft [Image #1]");
    expect(Array.from(document.querySelectorAll(".composer-image-reference")).map((el) => el.textContent)).toEqual(["#1"]);
  });
});
