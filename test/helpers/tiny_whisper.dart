// Un « Whisper » minuscule, aux mêmes entrées et sorties que « small », pour le
// vocabulaire de `tinyTokenizer()`. Quoi qu'on lui fasse écouter, il entend
// « la vie » en malgache : « la » à 0,5 s du passage, « vie » une seconde après,
// jusqu'à 2,5 s.
import 'dart:convert';
import 'dart:io';

List<int> _unpacked(String model) => gzip.decode(base64.decode(model));

final List<int> tinyWhisperEncoder = _unpacked(
  'H4sIAAAAAAAC/2VOTQqCQBj1c8ymL7KcgtoWtMgjtEmENkEQLdvI1HyVlCLNCC47SsfoMB4myXY9'
  'eD+LB+/xzrICXKGXZHlh4jNJUzxIC0hnuCdVnGhLMgt66MiSdAih/YJ20Ed+I8pVkuoJvMDGKUKK'
  'oIV/l9rE10QpymJtpKGZuy5zmSkBl2DK2aAdgd5MwGpQtX6BNXaY/z0Zos9B9NDmUHOHjL/HxwX+'
  'L4kRirrpfZuMV91anm7koDXwP8Dsmz3nAAAA',
);

final List<int> tinyWhisperDecoder = _unpacked(
  'H4sIAAAAAAAC/+3Xy24b1wEG4JC6hD5JG2cc39BcXDW9QEVVDe9MNomLoq3QNkXSbrwRaHFkERFI'
  'RhzFF6BAXyKL7LrpIm9S9A0K5E26aIeU5UiWSHGGqwKfFv44Z+Zc/p8CPKpc++Af/7kb7oW1tPvw'
  'MAnX+oPRcbrb742j1UHyJN1Y/003PUiOwodheh3WeskoPQjrX3YPj5NxtH44fNRPxxvrnwyS3w7T'
  'zbfCavdJf3znv6c/pb+XymEzvDPqjtPdz5OnuycTt7a3esnesJccbWWDUXk03lj77KA7SsL7IbsI'
  'K+njYbQ6mXR6gs3Xni/9ymTFW2dPWu6/mP3DkF2EleEgiUqDy6dGYbpuKA2icjrcWPm41wvvPh/L'
  'Bk4mr48Ou3tJtuyn3cGjJOvn+UBYmywUR6tHw8fjjWt/GYy/OE6SZ0l2oOlQWNvv76dZoKN4Y+UP'
  'x4fhTsg+hrXxQTYcre8lg/Qo2Vj57PjhZM9nydEwu5cmo+dnXukeHp7ueTNMrsLzOVGpdzLt9VDq'
  'ReVudvXxw3G4HbKPYS3pPzpIJ99Y92hj9ffJeBx+EKZXUXmwv7H6qyzb5rVJujvT7+NuFv4kyXb2'
  'QHw2x8/DanaQg5ANh/XpyeJst+wL/tVwsNdNz1d5M3tsPzvBODt4mn1Tv34y6g564adn1ig/zuY/'
  'mzE/K+fZOCo923gjuztOu4P0k/2T7/FuKGe/XeXkklt/vOKXKZSeRTdHR8k46+38nQuHKE8O8Wl4'
  'b/Z604HJircvrji9d/maP86Of+4UyeC7U1R+18sG++nTrKjJY7cvPnay9HcP/ihMCo6ivaPheLyb'
  'fZyMZ71sbZ956JJi4pnFxIWKiecUExcoJl6smDh/MfH8Yqozi6kWKqY6p5hqgWKqixVTzV9MdX4x'
  'tZnF1AoVU5tTTK1AMbXFiqnlL6Y2v5j6zGLqhYqpzymmXqCY+mLF1PMXU59fTGNmMY1CxTTmFNMo'
  'UExjsWIa+YtpzC+mObOYZqFimnOKaRYoprlYMc38xTTnF9OaWUyrUDGtOcW0ChTTWqyYVv5iWvOL'
  'ac8spl2omPacYtoFimkvVkw7fzHt+cV0ZhbTKVRMZ04xnQLFdBYrppO/mM6Zh/4U3r3wQnbh1ffW'
  'i5emBd59/xzuzVnxRTd3LllzTjk/maY+e5DL2/nZ9Lk7lzz3cj3vn9Rz4+Jr3vYV/cSz+4mL9RPP'
  '6ycu0k+8YD9xgX7OvAdHpUeb//7mbuXrr1auv3r/5A/+nX9+c3f/lZMfkrPtvXTdv+L58UvXSc79'
  'Er2TJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS'
  'JEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS/D9x88b1V++v9ZJRerBT+fpfzwdvVcrX'
  'S/fXv+weHifjncrJ6Ecfb76ZPbySPh7uVMqn86dDw0GyUymdDkXZ0Oqz5Gh4OvN0m3GajLLlvl17'
  'sU0pG16fDsdnxqPpePlxNvbR6QJvZ0fKls12Oti5frrV66d3NyurkxnZYe+9fO/0+sVKN6err3Wf'
  '9Cebli4Z3n754Pv9/fTpTqV6Ps1BNrpT+eu5waT/6CAbPJ3/4O1wrT8YHae7/d44eiN8r/JqdC2U'
  'K6WwEpUGD34RbiaDvWEvOdo96Pd6yWB3nHbTZBy9FbIOou+fPFn59rXsn7+tP3g3XD8eJ7t73b2D'
  'ZPfhUXewdxCFUKlci1YnTz5oh3dG3XG6+3nydPfku9va3uol0w22ssHodshSRm9Oly1XXp8cYpR9'
  '+OjBB+G92TOnA7PnXrrr81izdk1m73o6c+auyaxd48JZ4yWyxoWzxktkrRbOWl0ia7Vw1uoSWWuF'
  's9aWyFornLW2RNZ64az1JbLWC2etL5G1UThrY4msjcJZG0tkbRbO2lwia7Nw1uYSWVuFs7aWyNoq'
  'nLW1RNZ24aztJbK2C2dtL5G1UzhrZ4msncJZO4tm7YR3L/zfvOCL04fh3pypV6S9fN+F4l6+7xJ5'
  '4+J542XyxsXzLvr+9PC9sH44fNRPx9HNcCN75I0Xb+BhtfL1VysPt8PN0VEyTgbp1S/MX0yXrIbb'
  'F2fMPMbJnHO7XJF6/+IuV4Y9mbMVor2j4Xi8203TbGJ/OMjeqqM7IftjK4rOPj6Y/mVx9lRx7uxx'
  'gexx7uzxMtnjxbJXc2evFshezZ29ukz26mLZa7mz1wpkr+XOXlsme22x7PXc2esFstdzZ68vk72+'
  'WPZG7uyNAtkbubM3lsneWCx7M3f2ZoHszdzZm8tkby6WvZU7e6tA9lbu7K1lsrcWy97Onb1dIHs7'
  'd/b2Mtnbi2Xv5M7eKZC9kzt7Z5nsnTnZ43DrxTvEgi92tXDnkilXpD+/z0Lxz++zYP5fhhsX32+2'
  'Fywgzl9AXKSAOH8B8VIFzHnDu78aXrn+5v8AZS59pLF9BgA=',
);
