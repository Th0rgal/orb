// Both OpenCode loaders accept a local package. V1 calls "server"; V2 calls
// "setup". Neither implementation imports packages from the other runtime.
import v1 from "./opencode-v1.mjs";
import v2 from "./opencode-v2.mjs";
export default { ...v2, server: v1 };
