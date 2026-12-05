# Log of the run that fixed the board (2026-12-05)

This is the flasher's own log from the boot in which the firmware was rewritten. The messages are in Turkish
because the recovery ran with the original version of the script; the published `flash.ps1` prints the same steps
in English. Lines that only list the machine's process and service names were shortened (marked `[...]`) or left
out, and the hardware instance id of the graphics card was cut. Nothing else was changed.

## flash log

```
11:42:51.532  ==== 2026-12-05 firmware yazici (ACILIS) ====
11:42:51.556  kullanici=NT AUTHORITY\SYSTEM oturum=0 acilistan beri=16 sn guvenli mod=hayir
11:42:51.601  NVIDIA ekran surucusu (nvlddmkm): yuklu degil (durmus)
11:42:51.626  acilis denemesi 1 / 3
11:42:51.844  imaj dogrulandi (boyut, SHA-256, saglama)
11:42:51.876  calisan cakisabilecek programlar: [... 33 process names ...]
11:43:19.178  durdurulan hizmetler: [... 29 service names ...] | 15 sn icinde durmayan: [... 2 service names ...]
11:43:19.216  surec kapatildi: [... 6 processes ...]
11:43:19.290  I2C1 0x5B acildi (kayitli kimlik, 100 kHz)
11:43:20.830  cip yanit veriyor; saglama yaniti=0xEE (00=tamam, EE=bozuk)
11:43:20.844  cipteki baslik imajla uyusuyor (IT5702 MCU1)
11:43:21.249  +  2,0 sn  0x0F800 yazildi+dogrulandi
11:43:21.742  +  2,5 sn  0x0FC00 yazildi+dogrulandi
11:43:22.082  +  2,8 sn  0x10000 yazildi+dogrulandi
11:43:22.527    0x10400: dogrulama tutmadi (1 bayt), deneme 1
11:43:22.965  +  3,7 sn  0x10400 yazildi+dogrulandi
11:43:23.409  +  4,1 sn  0x10800 yazildi+dogrulandi
11:43:23.751  +  4,5 sn  0x10C00 yazildi+dogrulandi
11:43:23.983  +  4,7 sn  0x11000 yazildi+dogrulandi
11:43:24.211  +  4,9 sn  0x11400 yazildi+dogrulandi
11:43:24.437  +  5,1 sn  0x11800 yazildi+dogrulandi
11:43:24.675  +  5,4 sn  0x1F400 yazildi+dogrulandi
11:43:24.675  +  5,4 sn  ust bolgede veri sektorleri bitti (10 sektor)
11:43:25.324  +  6,0 sn  ust bolgede 54 sektor silindi
11:43:26.830  +  7,5 sn  saglama yaniti=0x00
11:43:26.834  FIRMWARE TAMAM: saglama 00. Cipe reset gonderiliyor.
11:43:29.858  reset sonrasi 0x5B yaniti: yanit yok = cip ana firmware ile acilmis olmali
11:43:29.879  ozet: dogrulanan sektor=10 silinen sektor=54 toplam I2C islemi=1593 gecici hata=0 sonuc=tamam cikis kodu=0
11:43:29.915  acilis hizmeti devre disi birakildi (is bitti)
11:43:29.915  bitti
11:43:31.746  ---- acilis sonrasi ----
11:43:31.893  geri baslatma: [... 29 services restarted, lines omitted ...]
11:43:35.823  acilis hizmeti devre disi (is bitti ya da deneme siniri)
11:43:40.607  harici GPU geri aciliyor: PCI\VEN_10DE&DEV_2B85[...] -> Device enabled successfully.
11:43:43.702  USB 048D:5702 gorunuyor mu: EVET
11:43:43.758  acilis sonrasi bitti
```

## service log

```
11:42:50.723  ==== 2026-12-05 hizmet basladi; kip=yaz acilistan beri=15 sn
11:43:29.934  yazici betigi bitti; cikis kodu=0 (0=tamam, 2=cip yanitsiz, 3=yarida sustu, 4=guvenlik durdurmasi, 1=hata)
11:43:43.772  acilis sonrasi adimi bitti; cikis kodu=0
11:43:43.774  hizmet kendini durduruyor
```

## Reading it

| Turkish in the log | Meaning |
|---|---|
| `acilistan beri=16 sn` | 16 seconds since the start of the Windows boot |
| `nvlddmkm: yuklu degil (durmus)` | the NVIDIA display driver is not loaded (the card was disabled for this boot) |
| `durdurulan hizmetler` / `surec kapatildi` | services stopped / processes killed before touching the bus (this took 27 seconds) |
| `saglama yaniti=0xEE` | the chip's checksum query answers `EE` = bad |
| `cipteki baslik imajla uyusuyor` | the header still in the chip matches the image |
| `yazildi+dogrulandi` | sector written and verified |
| `dogrulama tutmadi (1 bayt), deneme 1` | verify failed for 1 byte on the first attempt; the sector was rewritten |
| `ust bolgede 54 sektor silindi` | 54 sectors that are blank in the image were erased |
| `saglama yaniti=0x00` | the chip now reports a good checksum |
| `reset sonrasi 0x5B yaniti: yanit yok` | after the reset nothing answers at `0x5B` any more: the chip left upgrade mode |
| `harici GPU geri aciliyor` | the discrete graphics card is being re-enabled |
| `USB 048D:5702 gorunuyor mu: EVET` | the controller is back on USB |

The one verify mismatch at `0x10400` (11:43:22) coincides to the second with a corrected PCIe error that Windows
logged for the root port of the graphics slot.
