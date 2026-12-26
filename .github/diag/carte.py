# Provisoire : de quoi comprendre un plantage du calcul sur carte graphique.
# carte.py module <etapes>  : la meme bibliotheque que Musync, par Python
# carte.py musync <dossier> : le vrai musync.exe, avec un petit travail
import base64, faulthandler, json, math, os, re, struct, subprocess, sys, threading, time, wave

faulthandler.enable()
T0 = time.time()


def dire(*mots):
    print('%7.2f s ' % (time.time() - T0), *mots, flush=True)


source = open('test/helpers/tiny_voice_model.dart', encoding='utf-8').read()
modele = base64.b64decode(''.join(re.findall(r"'([A-Za-z0-9+/=]+)'", source.split('base64.decode(')[1])))


def module(etapes):
    # etapes : liste, ouvrir, tout ; et, separes par des virgules : arene, un, chemin, pile=<Kio>, fils
    choix = etapes.split(',')
    pile = [int(c[5:]) for c in choix if c.startswith('pile=')]
    if pile:
        threading.stack_size(pile[0] * 1024)
        fil = threading.Thread(target=lambda: _module(choix))
        fil.start()
        fil.join()
    else:
        _module(choix)


def _ailleurs(travail):
    rendu = []
    fil = threading.Thread(target=lambda: rendu.append(travail()))
    fil.start()
    fil.join()
    return rendu[0]


def _module(choix):
    import numpy as np
    import onnxruntime as ort
    import onnxruntime_ep_webgpu as carte
    faire = _ailleurs if 'fils' in choix else lambda travail: travail()
    ort.set_default_logger_severity(3)
    ort.register_execution_provider_library('webgpu', carte.get_library_path())
    cartes = [d for d in ort.get_ep_devices() if d.ep_name == 'WebGpuExecutionProvider']
    dire('cartes', [d.device.vendor for d in cartes])
    options = ort.SessionOptions()
    if 'arene' in choix:
        options.enable_cpu_mem_arena = False
    if 'un' in choix:
        options.intra_op_num_threads = 1
    options.add_provider_for_devices(cartes[:1], {'powerPreference': 'high-performance'})
    entree = modele
    if 'chemin' in choix:
        entree = os.path.abspath('diag/petit modele.onnx')
        open(entree, 'wb').write(modele)
    session = faire(lambda: ort.InferenceSession(entree, options))
    dire('modele ouvert', session.get_providers())
    hasard = np.random.default_rng(1)
    entrees = {
        'mix': hasard.random((1, 2, 343980), np.float32) * 2 - 1,
        'mag': hasard.random((1, 4, 2048, 336), np.float32) * 2 - 1,
    }
    attendu = ort.InferenceSession(modele, providers=['CPUExecutionProvider']).run(['spec', 'wav'], entrees)
    for tour in range(2):
        rendu = faire(lambda: session.run(['spec', 'wav'], entrees))
        dire('tour', tour, [float(np.abs(a - b).max()) for a, b in zip(rendu, attendu)])
    del session
    dire('ferme')


def musync(dossier, debogueur=None):
    dossier = os.path.abspath(dossier)
    ici = os.path.abspath(os.path.join('diag', 'travail'))
    os.makedirs(ici, exist_ok=True)
    chemin = os.path.join(ici, 'modele.onnx')
    open(chemin, 'wb').write(modele)
    morceau = os.path.join(ici, 'morceau.wav')
    with wave.open(morceau, 'wb') as w:
        w.setnchannels(2), w.setsampwidth(2), w.setframerate(44100)
        w.writeframes(b''.join(struct.pack('<hh', int(9000 * math.sin(i * 0.05)), int(6000 * math.sin(i * 0.031))) for i in range(25 * 44100)))
    travail = dict(
        job='voice', onnxRuntime=os.path.join(dossier, 'onnxruntime.dll'),
        card=dict(module=os.path.join(dossier, 'onnxruntime_providers_webgpu.dll'), trusted=None),
        model=chemin, libmpv=os.path.join(dossier, 'libmpv-2.dll'), song=morceau, folder=ici, name='essai')
    p = subprocess.Popen([os.path.join(dossier, 'musync.exe'), '--karaoke-worker', str(os.getpid())],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    erreurs = []
    threading.Thread(target=lambda: [erreurs.append(l) for l in p.stderr], daemon=True).start()
    if debogueur:
        subprocess.Popen([debogueur, '-p', str(p.pid), '-y', 'srv*C:\\symboles*https://msdl.microsoft.com/download/symbols',
                          '-cf', os.path.abspath('.github/diag/commandes.txt')],
                         stdin=subprocess.PIPE, stdout=open('diag/pile.log', 'wb'), stderr=subprocess.STDOUT)
        time.sleep(15)
        dire('debogueur attache')
    p.stdin.write((json.dumps(travail) + '\n').encode())
    p.stdin.flush()
    for ligne in p.stdout:
        dire(ligne.decode('utf-8', 'replace').strip()[:600])
    code = p.wait()
    dire('fin, code', code, hex(code & 0xFFFFFFFF))
    dire('dit aussi :', b''.join(erreurs).decode('utf-8', 'replace')[-3000:])


{'module': module, 'musync': musync}[sys.argv[1]](*sys.argv[2:])
dire('termine')
