# Demo animation

`docs/demo.gif` and `docs/demo.mp4` are rendered from `demo.html`, an HTML replica of aibar in the Dock. Every frame is a pure function of time, so the render is deterministic.

```sh
cd docs/demo
mkdir -p icons && swiftc export-icons.swift -o /tmp/export-icons && /tmp/export-icons icons
node render.mjs demo.html out/demo --fps 30 --width 960 --scale 2 --gif-limit-mb 999
# README GIF (smaller than the renderer's own):
ffmpeg -i out/demo.mp4 -vf "fps=20,scale=960:-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=floyd_steinberg:diff_mode=rectangle" -loop 0 ../demo.gif
cp out/demo.mp4 ../demo.mp4
```

Open `demo.html` directly in a browser to preview the loop. Needs Google Chrome, Node 22+ and ffmpeg.
