# Phos

A small language for Islander's new features: UI, vehicles (with a model and an interactions map), objects, GPU
code (shaders), world generation, maps, and which thread things run on. One `.phos` source compiles to the web game
(JS, complete) and to the app (Swift and Metal, growing kind by kind; until a kind is native it reaches the app
through its JS and js2swift, as the rest of the game does).

```
node tools/phos/phos.js build my-feature/ --target js --out out/        # phos-out.js for the web
node tools/phos/phos.js build my-feature/ --target js,swift --out out/  # and PhosOut.swift + shader-*.metal
node tools/phos/phos.js check my-feature/                               # errors only
node tools/phos/phos.js kinds                                           # what the language has
node tools/phos/test/run.js                                             # the tests (CI: .github/workflows/phos.yml)
```

`examples/` has a rowboat (model, vehicle, interactions map, HUD) and an island (thread, world, map, shader, object).

## The language

A file is a list of declarations: `kind Name { ... }`. Inside a block:

| form | meaning |
|---|---|
| `name: value` | a property (`moves: water`, `size: 4km`) |
| `tag name: value` | a named property (`seat driver: [0, 0.6, 0.2]`, `part hull: box(...)`) |
| `tag [name] { ... }` | a nested block (`physics { }`, `label speed { }`) |
| `var name = value` | state the code can change |
| `fn name(a: num) -> num { ... }` | a function |
| `on event(args) { ... }` | code run on an event (`on frame(dt: num)`, an action's name) |
| `@pure fn ...` | an annotation (pure: may run on any thread) |

New lines end items; `;` joins items on one line. Comments are `//` and `/* */`.

**Values.** Numbers can carry units, turned into meters, radians, seconds and kilograms: `4km`, `30cm`, `70deg`,
`200ms`, `140kg`. Colors are `#rgb`, `#rrggbb`, `#rrggbbaa`. Texts are `"..."`, with `{expr}` showing a value:
`"{round(speed * 3.6)} km/h"`. `[x, y, z]` of 2 to 4 numbers is a vector; longer, a list. `{ a: 1 }` is a record.

**Types.** `num`, `bool`, `text`, `vec2`, `vec3`, `vec4`, `color` (a vec4), `list<T>`, `record`, `any`. Types are
inferred; parameters may state them (a world's and a shader's must). Vector math works as in GLSL: `v * 2`,
`a + b`, `v.xz`, `c.r`.

**Code.** `let` (fixed), `var` (changes), `=`, `+=` `-=` `*=` `/=`, `if c { } else { }`, `for i in 0..10 { }`,
`for item in list { }`, `for i, item in list { }`, `while`, `return`, `break`, `continue`, `c ? a : b`, `x => x * 2`.
`&&` `||` `!` for true and false; `|` only joins inputs in an interactions map.

**Builtins.** `sin cos tan asin acos atan atan2 sqrt pow exp log abs floor ceil round sign fract mod min max clamp
mix step smoothstep length distance dot cross normalize vec2 vec3 vec4 rgb rgba noise(x, z, seed)
fbm(x, z, octaves, seed) hash len text num print`. Every target spells each one; noise gives the same numbers on
the web and in Swift (shaders use a GPU hash of their own).

## The kinds

| kind | what it is | web | app |
|---|---|---|---|
| `model` | parts: `box(size:)`, `sphere(r:)`, `cylinder(r:, h:)`, `cone(r:, h:)`, `plane(size:)`, `mesh(url:)`, each with `color at turn scale glow unlit shader custom metallic roughness opacity` | meshes | Swift data (PhosModel) |
| `vehicle` | `model`, `moves: ground/water/air`, `seat name: [x,y,z]`, `physics { any numbers }`, `place { }`, `interact { }`, state, code | complete | through JS |
| `object` | `model`, `place { near, on, spread }`, `interact { }`, state, code; events `spawn frame near far` and its actions | complete | through JS |
| `ui` | `shows: Vehicle`, `place: "bottom center"`, rows and columns of `label button bar image spacer` with live `text value visible`, `action:` and `on tap` | page elements | through JS (shown by IslanderJSOverlay) |
| `shader` | `uniform custom: vec4`, `fn shade(base, n, v, l, lit, uv, time) -> vec3` and helpers | GLSL, the engine's customFS | Metal (MSL) |
| `world` | `seed size sea`, pure functions (`height` required) | JS functions | Swift (native) |
| `map` | `world`, `size`, `runs: Thread`, `fn color(x, z) -> color` | drawn in web workers | Swift, on a dispatch queue |
| `thread` | `workers: 1..8`, `priority` | a web worker pool | PhosThread (dispatch queue) |

**The interactions map.** `interact { action: input | input ... }`, inputs `key("KeyE")`, `button("BOAT")` (an
on-screen button, shown while the thing is in reach or ridden), `stick("move.y")` (a touch stick, -1 to 1),
`axis(key("KeyA"), key("KeyD"))`, `near(3m)`. Code reads `input.action` (its value this frame) and runs
`on action { }` when it is pressed. Keys and buttons reach what the player rides, else the nearest thing within 4 m.

**In vehicle and object code:** `input`, `physics`, `part.name.glow / visible / color`, `position`, `time`,
`player.position / riding`, `move(by)`, `moveTo(to)`, `turnTo(heading)`, `forward(heading)`, `ground(x, z)`,
`show(ui)`, `hide(ui)`, `say(text)`; a vehicle's `enter(seat)`, `exit()`, `driven`. A model's front is -z (as the
player's): `forward(h)` is `[-sin h, 0, -cos h]`.

## How it is built

```
core/lex.js      text -> tokens (units, colors, interpolated texts; new lines end expressions)
core/parse.js    tokens -> AST: one grammar for every kind (a new kind needs no parser change)
core/check.js    each declaration against its kind's schema; the scopes; every body of code typed
core/types.js    the types, the builtins, typing code
core/compile.js  sources -> checked program -> each target's files
kinds/*.js       one file per kind: its schema, its checks, what its code can see, its output per target
backends/code.js code (functions, statements, expressions) printed as js, swift, glsl or msl
backends/js.js   the web target: phos-out.js
backends/swift.js the app target: PhosOut.swift, shader-*.metal, and phos-via-js.js for the kinds not yet native
runtime/phos-rt.js       the web runtime (window.phos): instances, input, riding, UI, threads, maps, meshes
runtime/PhosRuntime.swift the Swift runtime: math, vectors, noise (the web's numbers), threads, model data
```

**The web game** loads `phos-rt.js` then `phos-out.js`, calls `phos.attach(game)` once, `phos.frame(dt)` each frame
(its meshes go in the scene with the terrain's) and `phos.rideTick(dt)` where the player walks (true: a Phos vehicle
is ridden, the game skips walking).

## Adding to the language

- **A kind:** a file in `kinds/` exporting `{ kind, about, schema, check?, scope?, members?, emit: { js, swift? } }`
  and a line in `kinds/index.js`. The schema lists its properties, named properties, blocks, events, and whether
  it has state and functions (core/check.js says how). `scope` puts names in its code, each with its type and how
  it prints per target (`emit: { js: 'self.input' }`). Without `emit.swift` it reaches the app through JS.
- **A builtin:** its type in `core/types.js` (BUILTINS), its spelling per target in `backends/code.js` (BUILTIN),
  and, if it needs one, a helper in each runtime.
- **A target:** a module in `backends/` with `build(prog, sources) -> { files, report }`, a name in
  `core/compile.js` (TARGETS), and a language in `backends/code.js` if it prints code.
- **A kind going native in Swift:** add `emit.swift` to it; its declarations move from phos-via-js.js to
  PhosOut.swift by themselves.

## Swift: what is next

Native now: worlds, maps, threads, model data, shaders (Metal). Next, in order: vehicles and objects (their state
and code as Swift classes, the instance rules of phos-rt.js in PhosRuntime.swift), then UI (SwiftUI), then the
app's renderer drawing PhosModel parts and taking a shader's Metal (PHMetal does not take custom shaders yet).
Until each is done its kind runs in the app through js2swift, so a feature works on both from the start.

## Planned additions

Shaders: more uniforms (the engine takes only `custom` today). Threads: `@on(Thread) fn` for any pure work, not
only maps. Inputs: `tap()` on a thing (needs picking). Models: groups and moving parts (wheels, oars). Worlds:
feeding the terrain's own height (terrain.js) from a world's `height`.
