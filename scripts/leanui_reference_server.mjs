// The pinned page loads index and appEntry asynchronously. Vite starts dependency
// optimization on listen, so hold the initial HTML probe until the client graph
// has been transformed. No page is mounted or shared with a screenshot.
import { createServer } from "vite";

const server = await createServer({
  server: { host: "127.0.0.1", port: Number(process.env.ORB_TEST_PORT || 1447) },
  plugins: [{
    name: "reference-readiness",
    configureServer(vite) {
      let ready;
      vite.middlewares.use((req, res, next) => {
        if (req.url !== "/") return next();
        ready ??= prepare(vite.environments.client).catch(error => {
          // A broken entry is fatal. Do not keep answering the probe with 500.
          console.error(error);
          process.exit(1);
        });
        ready.then(() => next());
      });
    },
  }],
});
await server.listen();

async function prepare(client) {
  await Promise.all(["/src/bootstrap.ts", "/src/index.tsx", "/src/appEntry.tsx"].map(async path => {
    if (!await client.transformRequest(path)) throw new Error(`Missing reference entry: ${path}`);
  }));
  await client.waitForRequestsIdle();
}
