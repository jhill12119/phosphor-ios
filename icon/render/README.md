# Phosphor app icon: how it was rendered

Islander's RENDER path tracer (hqrender.js, live at dev.aqua-studios.com/editor/3-world), run headless on
carrara's NVIDIA T400. Live files are not changed: lib.js serves the page a copy of build.js with two hooks
(`window.__ev` to run code in the game's scope, `window.__icon` to add a mesh to each frame's draw list).

1. `node pgeo.js 0.08 > p.json`: the P (12 m tall, 3.2 m thick, 0.38 m rounded edges), meshed from its
   distance field (surface nets). About 90k triangles.
2. `SZ=1024 OUTPX=2048 ROWS=32 nice -n 19 taskset -c 0 timeout 4200 node stage.js render 160`
   - opens Islander (`?new=1&openworld=1&tertest=1&detail=high`) with high graphics on, starts play;
   - uses a fixed clearing in the forest near the spawn point (x -4256, z 2768; camera 20.5 m south, 1.6 m up,
     48 degree view). `SEARCH=1` searches for a clearing again instead;
   - puts the P there (concrete material class, color 0.5 gray), and a 747 and an A321 in the sky, gear up;
   - pins the camera, opens RENDER (on this device, f/8, autofocus), traces at 2048 x 2048 with passes of 32
     rows (bigger passes lose the GPU context headless), and stops at 160 samples per pixel (about 30 min);
   - writes out/render.png (RGBA, opaque). Converted to RGB for the icon.
   `node stage.js preview` takes a quick raster preview (out/preview.jpg) for framing.
The time of day is the game's clock when it runs (about 9:30 AM), so the light can differ slightly per run.
Paths inside the scripts point at the scratchpad they ran from (out/ beside the script) and at
/home/ubuntu/harmony-browse/node_modules/puppeteer-core and /srv/vh-render/chrome-headless-shell-linux64.
