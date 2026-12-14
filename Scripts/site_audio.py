"""Bundle each native keyboard profile into a single WAV for the web demo."""
import json
from pathlib import Path
import wave

root = Path(__file__).resolve().parents[1]
output = root / 'docs/audio'
output.mkdir(exist_ok=True)
profiles = {}
for manifest in sorted((root / 'Sources/Resources/SoundPacks/Keyboard').glob('*/pack.json')):
    pack = json.loads(manifest.read_text())
    clips = {}
    profiles[pack['id']] = dict(name=pack['name'], color=pack['accentHex'],
                                subtitle=pack['subtitle'], clips=clips)
    with wave.open(str(output / (pack['id'] + '.wav')), 'wb') as bundle:
        bundle.setparams((1, 2, 48000, 0, 'NONE', 'not compressed'))
        for category, events in pack['categories'].items():
            for event, samples in events.items():
                ranges = clips[category + '_' + event] = []
                for sample in samples:
                    with wave.open(str(manifest.parent / sample)) as clip:
                        assert clip.getparams()[:3] == (1, 2, 48000)
                        ranges.append([bundle.tell(), clip.getnframes()])
                        bundle.writeframesraw(clip.readframes(clip.getnframes()))
(output / 'profiles.js').write_text('const profiles = ' + json.dumps(profiles, indent=2) + ';\n')
