# Starwander: block world design

How to make planets out of small blocks that can be changed, cleaned up by robots, worn down by weather and built into cities, while the universe stays endless, loads without lag and remembers everything.

## 1. The core idea: world = formula + differences

Every place in the universe is described in three layers:

```
World(x) = Formula(x)  +  Plans(x)  +  Differences(x)
           (free)         (tiny)        (only where things changed)
```

| Layer | What it is | Size on disk |
| --- | --- | --- |
| **Formula** (the "compressed state") | The planet's natural shape, computed from its seed: big shapes from a short list of wave numbers (Fourier-style), fine detail from noise | Seed plus about 17 KB per planet |
| **Plans** | Things robots or the player have decided should exist: a city, a road, a factory. Stored as maths (shapes and equations), not blocks | A few bytes to a few KB each |
| **Differences** | Every block where the real world is not what Formula + Plans say: a hole you dug, a dropped block, half-built walls | About 3 bytes per changed block, stored as-is (uncompressed meaning: one record per block) |

The **target** is Formula + Plans, the tidy state the world "wants" to be in. The **differences** are the mess. The whole game mechanic follows from that:

- **Robots clean.** Each robot job takes one difference away: it mines a block that shouldn't be there, or fills a hole with material it carries. When a chunk has no differences left, its record is deleted. The world has literally compressed itself back into the formula.
- **Storage equals mess.** The size of the save file is a measure of how disordered the world is. The game can show it as a "tidiness" or "entropy" meter. Building a city costs almost nothing to store once it's finished (it's an equation). Only half-finished building sites and wild digging cost space.

### Why Fourier for the big shapes

Large terrain is stored as **spherical harmonics**, the Fourier transform on a sphere: about 64 × 64 ≈ 4,000 numbers per planet.

- **Erosion is nearly free.** Smoothing terrain over time is the heat equation, and in this form it has an exact answer: each wave number shrinks by `exp(-k · l(l+1) · time)`. To erode a planet for 10,000 years, multiply 4,000 numbers. There's nothing to simulate.
- **Big changes go back into the formula.** When robots flatten a whole valley, the change can be folded back into the wave numbers and the differences deleted. That is the "re-compression".

Fourier changes affect the whole planet, so they suit only big, smooth shapes. Local things (a city, a quarry) are better as **Plans** (local maths shapes) or **Differences**. Using wavelets instead of plain Fourier would be a later improvement for medium-sized areas.

### Changing the formula safely

The formula is not fixed forever. It changes in two controlled ways:

- **Erosion** makes it a pure function of time, `Formula(seed, t)`. Nothing needs saving.
- **Re-compression** folds a big change that is meant to stay (for example a quarry nobody will fill in) into the formula or a Plan. The differences are then deleted.

So that the visible world never jumps when the formula changes, **differences are absolute values** ("this block is air"), never offsets from the formula ("2 lower than the formula").

- Your edits stay exactly where they are, whatever the formula does underneath.
- Any difference that has become equal to the new formula is deleted automatically.

Re-compression rule: choose formula values that best fit the current world, then keep only the blocks it gets wrong as differences. Accept the new formula only if the total is smaller.

### Formula granularity: the main dial

There isn't one formula. It's a ladder of levels, each stored only where it isn't zero:

| Level | Covers | Resolution | Form |
| --- | --- | --- | --- |
| L0 | Whole planet | About 30 m | Spherical-harmonic wave numbers |
| L1 | 64 m tiles | About 4 m | Grid of wave numbers per tile |
| L2 | 8 m tiles | About 0.5 m | Same, finer |
| L3 | Blocks | 10 cm | Differences (absolute values) |

`World = L0(t) + L1(t) + L2(t) + Plans + Differences`. The number of levels, tile sizes and resolutions are settings.

- **Choosing the level (minimum description length).** When an area is re-compressed, try each level and keep whichever gives the smallest `bytes(coefficients) + bytes(remaining differences)`. Big smooth changes go into coarse levels. Sharp detail stays in L2 or as differences.
- **Erosion makes things coarser.** Fine levels fade fastest (wave number *l* shrinks by `exp(-k·l(l+1)·t)`). A tile whose numbers fall below a threshold is deleted, so the world gets simpler and cheaper by itself.
- **Speed.** Each block is computed as a sum over levels, so the results are cached per chunk and the cache is cleared when a level in that area changes.
- **Game mechanic.** The finest level a civilisation can write is a technology level. Early robots only write L0/L1, so detailed cities stay messy and expensive. Advanced ones write L2, which stores complex cities cheaply. Progress means better compression of the world.

### Who controls granularity

Three controls work together:

1. **Admin panel sets the limits.** For each level: detail, tile size, block size, real-block view distance, and the threshold for deleting faded tiles, each with a *finest allowed* value and a *default*.
2. **Progression unlocks finer levels.** The player starts with L1 shapes plus single blocks, unlocks L2 in mid game, and very fine equation detail late. The player picks the granularity for **each thing they build**. Finer looks better but costs more in the game (energy or crystals to "write" it), so storage becomes a game resource. Robots and people use their technology or culture level the same way.
3. **Hardware check.**
   - On first start, a 1-second benchmark measures how fast this Mac meshes blocks, its CPU cores, its memory and its graphics memory (Metal `recommendedMaxWorkingSetSize`).
   - For any setting, the game estimates frame time, memory and storage, and shows 🟢 smooth, 🟡 may stutter or 🔴 unlikely to run smoothly, with the reason.
   - The player gets a warning before choosing a level their Mac probably can't handle.
   - If the frame rate still drops, the real-block view distance shrinks a little automatically. Saved data is never affected.

The granularity actually used is `min(admin limit, unlocked by player or process, hardware-safe)`. The admin can override the hardware limit for testing.

## 2. Blocks

- **Size: 10 cm** (one tenth of a Minecraft block). That's 1,000 blocks in a cubic metre. 5 cm would be 8 times more blocks to store and draw, so 10 cm is the recommended start. The voxel engine can use any size, so it can be tried later.
- **Chunks** are 32 × 32 × 32 blocks (3.2 m cubes), grouped into **regions** of 16³ chunks for saving.
- **Block id:** 1 byte for the material (rock, soil, sand, ice, ore, crystal, metal, glass, and so on), plus optional extra bits.
- **The planet becomes 3D.** Today Starwander's terrain is a height map. For blocks it becomes a **density function** `d(x)` (solid where d > 0), which also allows caves and overhangs. Materials come from a second function `material(x)`: depth, height, slope, ore veins.
- **Tools:** at 10 cm, mining one block at a time would be tedious. The player's tool removes a ball of blocks (5 to 30 cm), and robots do the bulk work.

## 3. Drawing without lag

| Distance | How it's drawn |
| --- | --- |
| 0–40 m | Real 10 cm blocks: chunk meshes built on background threads, merging block faces into big rectangles |
| 40–300 m | Coarser blocks (20, 40, 80 cm), built from the same functions: nested rings of detail around the player |
| Beyond that | The smooth planet mesh Starwander already has, computed straight from the formula |

- Chunks without differences are computed from the formula, so nothing is read from disk.
- Chunks with differences read about 3 bytes per change: also fast.
- Meshing runs on all CPU cores. Only finished meshes are handed to the renderer, a few per frame, so frames never stall. This is the same trick the game already uses for its plant chunks.

## 4. Time without simulating everything ("lazy time")

An endless universe can't be simulated everywhere at once. The rule is: **simulate in detail only near the player, and work everything else out from the clock when you arrive.**

- Every chunk and planet stores **when it was last looked at**.
- When the player arrives, the game **fast-forwards** in one step:
  - Erosion: the exact formula above (wave numbers shrink).
  - Robots: a robot team has a work rate (blocks per hour). After a gap of Δt, the next `rate × Δt` jobs from its job list are done in one go, in the same order they would have happened.
  - Weather on loose blocks: dropped or loose blocks slowly settle and disappear. Each difference gets a "half-life" depending on its material, so whether a block survives is a pure function of its age.
- Near the player, the same rules run live, with visible robots carrying blocks. Far away they're just counters. It's one system with two levels of detail.

**Determinism matters.** Everything (jobs, erosion, robot spreading) must come out identical whether it was simulated live or fast-forwarded. Every random choice comes from `hash(seed, place, time step)` and never from a live random generator. Each save stores which **generator version** made it, so improving the terrain code later doesn't scramble old worlds.

## 4b. Processes: erosion, robots and people are the same mechanism

Anything that changes the world is a **process** that moves it towards a target. Erosion, robots and (later) people only differ in their settings:

| Setting | Erosion (nature) | Robots | People (sentient organics, later) |
| --- | --- | --- | --- |
| Target | Natural formula, smoothing over time | Formula + their Plans | Their own Plans: villages, farms, roads |
| Speed | Very slow | Fast | Medium, grows with population |
| Order of work | Most exposed first (peaks, edges, loose blocks) | Priority (supports first, nearest first) | Needs first (shelter, food, then beauty) |
| Finest formula level it can write | Coarse only (it can only smooth) | Technology level | Culture level |
| Materials | Return to raw ore, sand, soil | Mined, hauled, built | Gathered, crafted, traded |
| Overall effect | Always compresses | Compresses (cleans, builds as equations) | Adds mess first, then organises |

- **One engine:**
  - The jobs are always "World ≠ this process's Target", taken in its order.
  - The same lazy fast-forward applies: `rate × time away` jobs, chosen by hash, so the result is deterministic.
  - When an area is finished, it is re-compressed (folded into the formula or a Plan, and the differences deleted).
- **Several processes in one place:** each area follows the process with the highest strength there (presence × speed). Nature always runs underneath at its slow speed.
- **Abandonment** (section 8b) is simply erosion becoming the strongest process once robots or people stop maintaining a place.
- **People** are a later mechanic. They can build their own settlements, invite or resist robots, and have their places reclaimed by nature when they leave. They only need a new set of settings, not a new system.

## 5. Robots

| Robot | Job |
| --- | --- |
| **Cleaner** | Removes differences: mines extra blocks, fills holes (shrinks the save file) |
| **Miner** | Takes resources out of the formula ground (this creates differences, so it must be planned: a mine is a Plan with a hole in it) |
| **Hauler** | Carries blocks between mines, depots and building sites. Comes in sizes (tiny drone up to a big crawler) |
| **Builder** | Builds Plans bottom-up: it fills `Target − World`, lowest blocks first, so things are always supported |
| **Seeder** | Builds a beacon and robot factory on a new planet (spreading) |

**Jobs come from comparing target and world.** The job list for an area is `Target(x) ≠ World(x)`, sorted by priority (supports first, then closest to a depot). It's never stored, just recomputed for a chunk. A robot "claims" a job, travels, works and finishes. Materials are conserved: what a builder places must have been mined and hauled.

## 5b. Replicating, mining and recycling robots (design to think through)

These three have to work as one economy, or the robots either do nothing or fill the universe. Proposal:

**Everything is made of blocks.** A robot is built from mined blocks: for example a cleaner costs 40 metal and 10 crystal. When it breaks or is no longer needed, it is **recycled** back into those blocks. Nothing appears from nowhere and nothing disappears: the material loop is closed.

**Replication follows a growth curve, so it can be fast-forwarded.** A robot colony on a planet grows with the logistic curve

```
N(t) = K / (1 + ((K − N0) / N0) · e^(−r·t))
```

- `r` is the replication speed: how fast a factory builds a copy from mined material.
- `K` is the carrying capacity: limited by the planet's minable resources, its energy (sunlight, crystals) and an **admin cap**.
- Because the formula has an exact answer, a colony can be fast-forwarded over any gap without simulating each robot. The total mining done is the integral of `N(t)`, which also has an exact answer.

**Mining is always tied to a Plan.**
- Robots never dig at random. A mine is a Plan ("pit of this shape here"), so its hole is re-compressed into a cheap equation and not millions of differences.
- What gets mined is decided by `material(x)` inside the pit, so the yield is known in advance.

**Recycling closes every loop:**
- Abandoned robot structures (and later people's) decay into ore hills (section 8b). That's slow recycling done by nature.
- Recycler robots do the same quickly. They take apart unmaintained or unwanted structures and haul the blocks to factories.
- A dead or retired robot becomes raw blocks again.

**Roles and limits:**

| Robot | Needs | Makes | Limit |
| --- | --- | --- | --- |
| Miner | Energy, a mine Plan | Raw blocks | Pit size, yield |
| Hauler | Energy | Moves blocks | Carry size, speed (small drones up to big crawlers) |
| Factory | Blocks, energy | New robots (replication), parts | Build time `1/r` |
| Builder | Blocks | Builds Plans | Work rate |
| Recycler | Energy | Raw blocks from old structures | Work rate |
| Cleaner | Energy | Fewer differences (re-compression) | Work rate |

**Open questions:**
1. Can replication ever run out of control? (Suggestion: never above `K`; the admin sets the cap.)
2. Do robots need energy, and what kind (sunlight, crystals)? That decides which planets they like.
3. Can the player's own robots and the singularity's robots compete for the same resources?
4. How visible should hauling be: real little robots carrying blocks near the player, counters everywhere else?

## 6. Cities made of equations

A Plan is a small tree of maths shapes, built up the way 3D artists combine solids:

- **Shapes:** box, cylinder, sphere, plane, wave `y = a·sin(bx)·cos(cz)`, gyroid (a natural honeycomb-like surface), spiral, fractal tower.
- **Operations:** join, cut away, repeat in a grid, twist, mirror, scale with height.
- **Example:** "a ring of 12 towers, each one a twisted box whose height follows a sine wave" takes a few dozen bytes, yet it's millions of blocks once built.

**Progression.** The player starts with simple shapes (wall, floor, box). New shapes and operations unlock through play: waves, repeats, gyroids, fractals, and finally self-replicating factories. Robots with no player instructions grow their own cities from the singularity's built-in "style" equations, chosen by the planet's seed. Every machine city looks different but follows rules.

## 6b. Building a base: instructing robots, phase by phase

The player builds cities by giving robots **construction orders**, not by placing every block. Robots work like a real building site, in a fixed order. Each phase unlocks with progression, and in any area it only starts once the phase before it is finished there.

| Phase | Unlocked at | Robots do | In the world |
| --- | --- | --- | --- |
| 0. Survey | Start | Scan the site, project the blueprint as a hologram | Player places and rotates the blueprint |
| 1. Mining | Tier 1 | Open a quarry, cut blocks, stack them at a depot | Pit (a Plan) and stockpiles |
| 2. Infrastructure | Tier 2 | Level the site, lay foundations, power (solar, crystal generator), paths | Flat pad, slabs, power lines |
| 3. Logistics | Tier 3 | Depots, haul routes, staging areas, hauler robots | Material flowing from mine to site |
| 4a. Frame | Tier 4 | Columns and beams, bottom-up, supports first | Building skeleton |
| 4b. Shell | Tier 4 | Floors, walls, roof, windows | The building closes up |
| 4c. Interior | Tier 5 | Inner walls, stairs, doors | Rooms |
| 4d. Services | Tier 5 | Lights, power inside | Lights come on |
| 4e. Furnishing | Tier 5 | Furniture and fittings, last | Finished base |

**One blueprint, in layers.** A building is one equation (section 6). Every part carries a phase tag (frame, shell, interior, services, furnishing). Robots build `Target(phase) − World`, lowest and best-supported first.

**Bill of materials.** For every phase, the blueprint gives the exact block count of each material. It drives how much to mine, how many haulers are needed, and the bottleneck shown to the player ("waiting for 340 glass").

**Jobs open only when ready.** A job becomes available when what it depends on is done (a beam needs its column) and its materials are on site. Real construction order comes out of this naturally. The order panel shows a progress bar per phase and what's blocking it.

**Storage: a construction site is a few counters.** The build order is fixed and deterministic, so the world is "the blueprint with its first *n* jobs of each phase done". Only *n* is stored ("frame: 8,412 of 12,000"), not the blocks. Fast-forwarding is `n += robot rate × time`. A half-built city costs about the same as a finished one: a few hundred bytes.

**How it ties in:**
- Levelling a site is folded into the coarse formula (re-compression).
- Quarries are Plans.
- Abandoned bases run the phases backwards as they decay (furnishing first, frame last) and end as ore hills (section 8b).
- Admin settings: robot rates per phase, tier unlock levels, and the dependency rules.

## 7. Robots spreading through the universe

The robot civilisation spreads without anything being simulated:

- There is an **origin** star system with a start time. The robots reach any other system at `arrival = origin time + distance / spread speed + hash jitter`, which can be calculated for any star among infinitely many.
- How far a system has got depends on `now − arrival`: a beacon first, then a factory, then a town, then a city.
- **Invitation:** the player can build a beacon to call the robots. That adds a new origin, so the save stores a short list of origins (a few bytes each).
- **No robots:** planets without robots only get the slow natural changes: erosion, loose blocks settling.

## 6c. Reusable building sections

Cities are filled with reusable **sections**: small building pieces that are equations, like the towers.

- A street grid (64 m blocks, 10 m streets with sidewalks, lane lines and zebra crossings) covers the snowflake.
- Each block holds 4 lots, or one standalone section that fills the block.
- A normal lot stacks a **base** (ground floor), a **middle** (repeated 3 m storeys) and a **roof**.

| Layer | Sections |
|---|---|
| Base | shopfront, glass lobby, colonnade, car park, loading dock |
| Middle | flats with balconies, office curtain wall, brick lofts, stone apartments, laboratory, vertical farm, hotel |
| Roof | roof garden, solar array, water tank, antenna mast, helipad, glass dome, pitched roof, plant room |
| Standalone | park, fountain square, factory, warehouse, power plant, greenhouse, sports ground, robot yard |

- Districts set the mix: offices and hotels in the centre (8–20 storeys), housing in the ring (4–10), and industry in the arms near the depot (2–6).
- Colours, storey counts and roof choices come from the city seed.
- So a lot is a handful of numbers, and the city is still saved as blueprint + 1 counter.
- Every section has frame, shell, interior and furnishing parts, so the robots build them in the usual phases.
- Sections have a coarse far version, which keeps slabs, roofs and trees visible from the air.

There are 28 section types so far, and about 60 variants with colours and options. The plan is to grow to about 200 and add a section gallery in the admin panel.

## 6d. Futuristic buildings (smooth meshes)

Buildings are no longer made of blocks. They are smooth 3D models generated in code with the same steps Blender uses: lathe, loft, sweep, bevelled rounded rectangles and arrays. Only the ground (streets, plaza, terrain) stays in blocks.

- **Designs:**
  - twisting glass spire
  - diagrid tower
  - ring-stack tower with sky gardens
  - terrace garden tower
  - dome habitat
  - arcology
  - ribbon blob tower
  - twin towers with sky bridges
  - landing pad pylon with shuttle pod
  - wave pavilion
  - crystal shards
  - solar tree park
  - city ring wall
  - hangar
- **Materials:** PBR glass with lit windows at night, white composite panels, brushed metal and glowing light lines.
- **Curvature:** each mesh is modelled flat and bent along the planet's curve vertex by vertex.
- **Distance versions:** each building has a detailed and a simple version, switched by distance.
- **Construction:** 6 lanes of robots build one building each at a time, starting nearest the centre. A metal frame rises first and the skin follows behind a cut line, done in the shader, so it costs nothing to store.
- **Collision:** each building has a simple invisible shape in the city equation, used for walking and digging.
- **Storage:** still blueprint + 1 counter.
- **Your own Blender models:** put .usdz, .usdc, .obj or .scn files in `~/Library/Application Support/Starwander/sections/`. About a quarter of the normal lots then use them, scaled down to fit (see ModelImport.swift).

## 8. Saving (persistent and endless)

```
save/
  universe.json            galaxy seed, generator version, robot origins, player
  systems/<id>/<planet>/
    planet.json            wave numbers (if changed), last visit time, plans list
    regions/r_x_y_z.bin    differences for 16³ chunks, compressed with LZFSE
```

- A region file only exists where something changed. An untouched planet costs 0 bytes. A visited one costs kilobytes.
- Inside a region, each chunk stores a list of `(block index: 2 bytes, material: 1 byte)`, or a full chunk when that's smaller. It's compressed with Apple's built-in LZFSE.
- Saving happens on a background thread, a little at a time: write to a new file, then swap it in, so a crash never corrupts the save.
- Loading only reads what's near the player, while flying down to a planet. That hides the loading.

## 8b. Abandonment: everything returns to the formula

Places that nobody (player or robot) looks after slowly go back to their most compressed state. This keeps the universe's total storage close to the amount of things that are actually maintained.

| Stage (game time, set in the admin panel) | What you see | What's stored |
| --- | --- | --- |
| Maintained | Working city, robots repairing | Plan + small differences |
| Abandoned (after 7 days) | Lights off, dust, loose blocks fall | + "abandoned since" time |
| Ruin (30 days) | Towers crumble from the top and outside, rust, holes | Plan with a growing erosion mask |
| Overgrown (1 year) | Rubble mounds, plants, stumps | Faint Plan + gentle bump in the coarse formula |
| Reclaimed (10 years) | Natural land with a rich ore seam underneath | A few bytes: a mineral deposit record |

- **Crumbling is a formula of time, not a simulation:** `Shape(x) − Noise(x) × Decay(material, t)`. Each block's lifetime is its material's lifetime × `hash(position)`, so walls lose blocks one by one, the same for everyone, whenever you arrive.
- **Material lifetimes:** glass and wood are short, metal medium (it rusts first), stone and concrete long.
- **Materials are conserved** (with a small loss) and go back into the ground: metal → iron ore, wiring → copper or rare ore, glass → sand, concrete → gravel or limestone, crystal tech → crystal veins. A reclaimed city leaves an ore-rich hill, like the mounds left by ancient towns.
- **Effects on storage:** a reclaimed city goes from gigabytes to bytes. A fully reclaimed system has its save files deleted and is regenerated from its seed.
- **Gameplay:** your buildings last while robots maintain them. The spreading robot civilisation leaves ancient machine ruins and ore hills on far planets.

## 8c. Admin panel

For now, every rule's numbers are set by a "system administrator" panel rather than fixed in code. It's a separate Mac window (menu **World › Admin…** or **Cmd+,**), and its settings are saved in `settings.json` next to the save.

| Group | Settings |
| --- | --- |
| Time | Game speed (game hours per real minute), pause world time, jump forward by X days (to test) |
| Abandonment | Time to abandoned, ruin, overgrown and reclaimed; material lifetimes; how much material is lost when it returns to the ground |
| Processes | For each process (erosion, robots, later people): speed, order of work, finest formula level it can write, material rules, strength |
| Formula granularity | Number of levels; detail and tile size of L0, L1, L2; block size; real-block view distance; faded-tile threshold. Each has a finest allowed value and a default, with a 🟢/🟡/🔴 hardware estimate |
| Re-compression | On or off, how often it runs, minimum saving needed before the formula changes |
| Robots | Work rates, spread speed across the universe, robot technology level (finest formula level they can write) |
| Hardware | Benchmark result, cores, memory, graphics memory, predicted frame time for the current settings, override switch |
| Storage | Live readout: bytes per level, number of differences, save size, entropy meter |

Changes apply straight away, so their effect can be watched live (for example: set "reclaimed" to 2 minutes and watch a city crumble).

## 9. Build order

1. ✅ **Admin panel + settings file**, hardware benchmark and FPS/CPU/RAM/GPU readout.
2. ✅ **Voxel planet** (first version, see below): the 3D density function, 10 cm chunks near the player with coarser rings further out, mine and place blocks, save and load the differences. *(The foundation: everything else needs it.)*
3. **Target vs world** (erosion ✅ done; robots and the entropy meter next): the entropy meter, little cleaner robots, natural weathering of loose blocks, lazy fast-forward when you return.
4. **Plans and builders:** the shape-and-operation system, miner, hauler and builder robots, materials conserved.
5. **Spreading:** robot civilisation arrival times across the universe, beacons, machine cities from style equations.
6. **Progression:** unlocking shapes and operations, factories, and the player designing cities.
7. **Later:** how robots and living creatures affect each other.

## What is built so far

- **10 cm blocks** around the player. The range is set by the admin and by progression (key **G**). Beyond it, the smooth planet. The smooth ground is cut out exactly where real blocks are drawn, and the cut only moves once every block chunk inside it is ready, so no holes show.
- **Formula + differences.** Each block is `difference ?? formula(x)`. Differences are absolute values. A difference that equals the formula is deleted at once.
- **Dig and build** with a ball brush (left and right click, or R2 and L2). Brush sizes and detail ranges unlock with builder levels.
- **Re-compression (L2) is live.** When a changed block's lifetime runs out, it is not forgotten. It is folded into the planet's terrain-edit layer (0.5 m cells in 8 m tiles), keeping the material column by column: holes stay holes, towers slump into mounds, floating blocks fall. A gentle blur rounds the edges (that's the erosion). The far planet mesh, plants and creatures follow the new shape. Tested: a 35,412-block crater (70 KB of differences) became 362 bytes of formula after a year, and the crater is still there. Admin switch: off = nature restores the original shape.
- **Erosion** is the first process. Each difference has a lifetime from `hash(position)` × the half-life × material factors. The same check runs live every 2 seconds and when catching up after time away, so both give identical results (tested: two runs of "+30 days" both left exactly 645 of 908 blocks).
- **Saving:**
  - `universe.json` holds the player, inventory, progress and game time.
  - `systems/<n>/<planet>.vox` holds one planet's differences, compressed with LZFSE: 908 changed blocks took 2.8 KB, and 131 bytes after a year of erosion.
  - It saves every 20 seconds, when paused, and on quit.
- **Admin panel** (Cmd+,): all settings, live stats, jump forward in time, reset a planet, and hardware traffic lights.
- **On screen:** FPS, CPU, RAM, GPU busy and GPU memory, plus a **world storage metric**: changed blocks, the universe save size, and how big the planet would be as raw blocks.
- **Robot snowflake city (first construction order).**
  - **Ordering it:** press B. Robots build a Koch snowflake city (3 iterations, 20 m radius) in front of you, in 7 phases.
  - **Ground work is formula, not blocks:** the quarry bowl, the levelled site, the concrete pad and the road all come from `CityGround`, driven by the progress counter.
  - **Buildings are block jobs** in a fixed order, bottom-up and sweeping around the centre:
    - snowflake walls with windows
    - towers on every tip, with heights by fractal level (10 m, 6 m, 3.5 m)
    - an 18 m centre tower
    - floors and lights
  - **Saved** as the blueprint parameters + one counter (about 160 bytes). Robots keep working while you're away (lazy time).
  - **Seen from far away:** the buildings have their own meshes outside the real-block area.
  - **Admin:** number of robots, blocks per robot per game second, city radius, and cancel.
- **Big cities as an equation.** A city of any size (default 800 m across) is built from one blueprint function. A block is built when its place in the order (phase → height layer → angle) comes before the progress counter, so nothing per block is stored.
  - **Shape:** the city is laid on the sphere and follows the planet's curve. Towers are sized by fractal level, up to 360 m.
  - **Interiors:** a stair core with a walkable spiral staircase, 8 m rooms with doorways, carpets, tables, beds, plants and ceiling lights, and windows that glow at night.
  - **Its own block grid:** the city is drawn on a grid aligned with it (bent along the curve), at 10 cm near you and 2 m far away, with textured physical materials (concrete panels, framed glass, brushed metal, wood, carpet, plaster, stone paving) and corner shading.
