#!/usr/bin/env python3
"""Rights-free synthetic host decoder probe; never plays audio or contacts Plex."""
import datetime,hashlib,json,math,pathlib,shutil,struct,subprocess,wave
root=pathlib.Path(__file__).resolve().parents[2]
out=root/'artifacts/audio-probe'
media=out/'media'
media.mkdir(parents=True,exist_ok=True)
with wave.open(str(media/'reference.wav'),'wb') as f:
    f.setnchannels(1);f.setsampwidth(2);f.setframerate(44100)
    f.writeframes(b''.join(struct.pack('<h',round(14000*math.sin(2*math.pi*440*i/44100)+5000*math.sin(2*math.pi*1700*i/44100))) for i in range(44100)))
ffmpeg=shutil.which('ffmpeg')
manifest={'date':datetime.datetime.now(datetime.timezone.utc).isoformat(),'scope':'Host AVAudioFile decode and seek only; no iOS, HTTP, gapless, EQ, or physical output qualification.','rights':'Original generated synthetic waveform; no third-party music or artwork.','host':subprocess.check_output(['sw_vers'],text=True),'xcode':subprocess.check_output(['xcodebuild','-version'],text=True),'formats':[]}
files=['reference.wav']
if ffmpeg:
    manifest['ffmpeg']=subprocess.check_output([ffmpeg,'-version'],text=True).splitlines()[0]
    for filename,codec,extra in [('pcm.aiff','pcm_s16be',[]),('alac.m4a','alac',[]),('flac.flac','flac',[]),('aac.m4a','aac',['-b:a','192k']),('mp3.mp3','libmp3lame',['-b:a','192k']),('vorbis.ogg','libvorbis',['-q:a','5']),('opus.opus','libopus',['-b:a','128k']),('wavpack.wv','wavpack',[]),('wma.wma','wmav2',['-b:a','128k'])]:
        command=[ffmpeg,'-v','error','-y','-i',str(media/'reference.wav'),'-c:a',codec,*extra,str(media/filename)]
        p=subprocess.run(command,capture_output=True,text=True)
        item={'file':filename,'encoder':codec,'encodeExit':p.returncode}
        if p.returncode==0:
            files.append(filename);item['sha256']=hashlib.sha256((media/filename).read_bytes()).hexdigest()
        else: item['error']=p.stderr[-1000:]
        manifest['formats'].append(item)
manifest['referenceSHA256']=hashlib.sha256((media/'reference.wav').read_bytes()).hexdigest()
binary=out/'native-decode-probe'
subprocess.run(['xcrun','swiftc',str(root/'research/audio/native_decode_probe.swift'),'-o',str(binary)],check=True)
subprocess.run([str(binary),str(media),*files],check=True,capture_output=True)
(out/'manifest.json').write_text(json.dumps(manifest,indent=2))
shutil.copyfile(media/'results.json',out/'results.json')
print((out/'results.json').read_text())
