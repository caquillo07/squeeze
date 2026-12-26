# Test media

`bars_bframes_aac.mp4` is synthetic: four flat color bars (red, green, blue, white; 64×64,
25 fps, 2 seconds) with a little noise, and a 440 Hz tone. H.264 with two B frames between
references and a keyframe every 20 frames, AAC mono at 44.1 kHz. Made with:

```sh
ffmpeg \
    -f lavfi -i "color=red:s=16x64:r=25:d=2" -f lavfi -i "color=lime:s=16x64:r=25:d=2" \
    -f lavfi -i "color=blue:s=16x64:r=25:d=2" -f lavfi -i "color=white:s=16x64:r=25:d=2" \
    -f lavfi -i "sine=440:r=44100:d=2" \
    -filter_complex "[0][1][2][3]hstack=4,scale=out_color_matrix=bt601:out_range=tv,format=yuv420p,noise=alls=3:allf=t[v]" \
    -map "[v]" -map 4 \
    -c:v libx264 -crf 30 -x264-params bframes=2:b-adapt=0:b-pyramid=none:keyint=20:scenecut=0 \
    -colorspace smpte170m -color_range tv -c:a aac -b:a 48k \
    -fflags +bitexact -flags:v +bitexact -flags:a +bitexact bars_bframes_aac.mp4
```

`red_aac_48k.mp4` has no B frames and 48 kHz sound that is loud from the first sample. A
seek to its first keyframe misses the sound packet before it, which one with B frames
happens to include. AAC noise (PNS) is off because it decodes differently each time. Made
with:

```sh
ffmpeg \
    -f lavfi -i "color=red:s=64x64:r=25:d=2" \
    -f lavfi -i "aevalsrc=0.25*cos(2*PI*440*t):s=48000:d=2" \
    -c:v libx264 -crf 30 -x264-params bframes=0:keyint=20 -pix_fmt yuv420p -c:a aac -b:a 64k -aac_pns 0 \
    -fflags +bitexact -flags:v +bitexact -flags:a +bitexact red_aac_48k.mp4
```

Only add media we made ourselves or may redistribute.
