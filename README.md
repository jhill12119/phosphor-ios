# Phosphor for iPad and iPhone

A native Swift + Metal player for Phosphor 3 projects (the web engine at dev.aqua-studios.com/editor/3).
Sign in with a VHproduct account, pick a project from your drive, play it.

- `Phosphor/Account.swift`: sign-in (auth.vhproduct.com, back through phosphor.vhproduct.com/app-return.html as phosphorvh://), the API.
- `Phosphor/Project.swift`: the project JSON, read like the web creator's migrate().
- `Phosphor/Game.swift`: play mode, ported from creator.html (player controller, collision, triggers, logic blocks).
- `Phosphor/Renderer.swift`, `Shaders.metal`: Metal drawing, matching phosphor.js's lit shading, fog and sky.

Built by GitHub Actions (`build.yml`), published by `~/vh-ios/tools/publish.sh`. Not yet: imported models and
materials, shadows, outlines, NPC dialog, screen UI elements, dynamic physics bodies, multiplayer, Islander.
