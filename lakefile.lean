import Lake
open Lake DSL

-- Release builds audit the entire native graph together. Each package can
-- still be built independently from its own directory for development.
package «orb-workspace»

require «orb-core» from "lean/OrbCore"
require «orb-locald» from "lean/OrbLocald"
require «orb-client» from "lean/OrbClient"
