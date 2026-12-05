# Gigabyte Z790 AORUS XTREME'de brick olmuş ITE IT5702 RGB denetçisini yazılımla, Windows içinden kurtarma

*English: [README.md](README.md)*

Anakartın RGB denetçisi (ITE IT5702, USB `048D:5702`), Gigabyte'ın "IT5701/IT5702 firmware güncellemesi" yarıda
kalınca ortadan kayboldu. RGB Fusion / GCC kartı artık görmüyordu, USB aygıtı yoktu ve gücü kesmek geri
getirmiyordu. Bu depoda ne bulunduğu, firmware'i hiçbir donanım programlayıcı kullanmadan kartın kendi I2C hattı
üzerinden yeniden yazan betikler ve işlemi tekrarlamak için adım adım bir rehber var.

> **Önce bunu okuyun**
>
> - Bu yöntem **bir kez, tek bir kartta** çalıştı: Z790 AORUS XTREME (rev. 1.0, "X" olmayan), BIOS F15a, imaj
>   `5702_V1.10.2_700S_XTREME_MCU1.bin`. Bunun dışındaki her şey denenmemiştir.
> - Yanlış adrese giden bir silme komutu çipin boot bloğunu yok edebilir. Ondan sonra yalnızca donanım
>   programlayıcı işe yarar. Betiklerde buna karşı birkaç önlem var ama güvence yok. Bkz. [Riskler](#riskler).
> - Bu çiple Windows içinden konuşmak deneme sistemini bir kez çökertti (ekran kartı veri yolundan düştü, mavi
>   ekran `0x116`). Aşağıdaki yöntem bu olaya göre tasarlandı.
> - Gigabyte ya da ITE ile bir bağı yoktur. Hiçbir garanti verilmez. Kartınız garanti kapsamındaysa güvenli yol
>   Gigabyte desteğine başvurmaktır.

## Sorununuz bu mu?

Etkilenen kartta şunların hepsi doğruydu:

1. Gigabyte'ın IT5701/IT5702 RGB firmware güncellemesi (`mb_utility_GBTIT5701-5702Update`) tamamlanmadı (burada
   yaklaşık %47'de durmuş; neden durduğu bilinmiyor).
2. Sonrasında anakart RGB'si artık denetlenemiyordu.
3. `VID_048D&PID_5702` kimlikli USB aygıtı artık yok:

   ```powershell
   Get-PnpDevice -PresentOnly | Where-Object InstanceId -match 'VID_048D&PID_5702'
   ```

   hiçbir şey döndürmüyor.
4. Tam güç kesme (PSU anahtarını kapatmak ya da fişi çekmek) bir şey değiştirmedi.
5. `diagnostics\probe-checksum.ps1` (salt okunur, rehberin 3. adımı) **`EE`** yanıtını veriyor.

5. madde `00` diyorsa ya da tam güç kesmeden sonra hiçbir şey yanıt vermiyorsa durumunuz farklıdır; bu araç size
göre değildir.

## Asıl sorun neydi

Çipte, güncelleme aracının hiç yeniden yazmadığı küçük bir boot bloğu var. Boot bloğu her açılışta ana firmware'in
sağlama toplamını denetliyor. Toplam tutmuyorsa çip "yükseltme modunda" kalıyor: USB'de görünmüyor ama kartın iç I2C
hattında `0x5B` adresinde yanıt veriyor.

Flash'ın dökümü güncellemenin tam olarak nerede öldüğünü gösterdi:

| Flash aralığı | Bulunan içerik |
|---|---|
| `0x2000–0xF7FF` | yeni firmware (V1.10.2), sağlam |
| `0xF800` sektörü | ilk 612 bayt yazılmış, kalanı boş — araç bu sektörün 5 veri parçasından 3'ünü göndermiş |
| `0xFC00` ve sonrası | önceki, daha uzun firmware'in kalıntıları |

Yani firmware yarı yeni yarı eskiydi, sağlama toplamı tutmuyordu ve boot bloğu onu başlatmayı reddediyordu. Çözüm
yazmayı bitirmek: `0xF800`'den sonraki sektörleri yeniden yazmak, boş olması gerekenleri silmek ve çipin toplamı
yeniden denetlemesini sağlamak. Protokol ayrıntıları [docs/protocol.md](docs/protocol.md) dosyasında (İngilizce).

## Neden açılışta çalışan bir hizmet

Akla ilk gelen yol, yani çiple normal çalışan Windows içinden konuşmak, tekrar tekrar başarısız oldu:

- Masaüstü açıkken SPI "follow mode" ile okuma: çip iki başarılı okumadan sonra yanıt vermeyi kesti, aynı saniyede
  ekran kartı PCIe veri yolundan düştü ve Windows `VIDEO_TDR_FAILURE (0x116)` ile çöktü.
- İzleme yazılımları durdurulmuşken daha yumuşak bir okuma: çökme olmadı ama çip yaklaşık 10 saniyelik trafikten
  sonra yine sustu ve ekran kartı yuvasında yine düzeltilmiş bir PCIe hatası kaydedildi.
- Çip bir kez susunca yeniden başlatmalarda da sessiz kaldı. Onu yalnızca **tam güç kesme** geri getirdi.

İşe yarayan çalıştırma üç şeyi farklı yaptı; hangisinin belirleyici olduğu bilinmiyor:

1. **Açılış sırasında**, geçici bir Windows hizmetinden, Windows açılışının yaklaşık 15. saniyesinde çalıştı.
2. Hatta dokunmadan önce bulduğu **bütün RGB / sensör / izleme hizmet ve süreçlerini durdurdu**.
3. **Harici ekran kartı** o tek açılış için Aygıt Yöneticisi'nde **devre dışı bırakılmıştı**; böylece PCIe
   yuvasındaki bir takılma ekran sürücüsü çökmesine dönüşemezdi.

O çalıştırmanın sonucu: 10 sektör yazıldı ve doğrulandı, 54 sektör silindi, 7,5 saniyede 1593 I2C işlemi yapıldı,
çip sağlama toplamını `00` bildirdi, sıfırlandı ve iki `048D:5702` USB aygıtı da geri geldi. Bir bayt bir kez
doğrulamada tutmadı (yine bir düzeltilmiş PCIe hatasıyla aynı saniyede); sektör yeniden yazılıp doğrulandı. O
çalıştırmanın kaydı [docs/example-logs](docs/example-logs/2026-12-05-successful-run.md) altında.

## Denenen yapılandırma

| | |
|---|---|
| Kart | Gigabyte Z790 AORUS XTREME (rev. 1.0), BIOS F15a |
| Denetçi | ITE IT5702, USB `048D:5702`, yükseltme modu I2C hattı `I2C1`, adres `0x5B` |
| İmaj | `5702_V1.10.2_700S_XTREME_MCU1.bin`, 129.024 bayt, SHA-256 `A5843456870C4C4142DEBE87952FDC4E2EF6D46ABE36E65ED9D2B103C8D7FC5F` |
| Grafik | x16 yuvasında NVIDIA kart, Intel dahili grafik açık |
| İşletim sistemi | Windows 11 Pro, Windows PowerShell 5.1 |

## Rehber

### 0. Gerekenler

- **Windows PowerShell 5.1** bulunan Windows 10/11 x64 (`powershell.exe`; betikler PowerShell 7'de çalışmaz).
- Yönetici hesabı.
- Intel Serial IO I2C sürücüsü kurulu olmalı (Aygıt Yöneticisi'nde "Intel(R) Serial IO I2C Host Controller").
  Üreticinin güncelleme aracı da buna gerek duyduğu için normalde kuruludur.
- Bu depo yerel bir diskte, SYSTEM hesabının yazabildiği bir klasörde olmalı (ağ ya da bulutla eşitlenen bir klasör
  olmasın): açılış hizmeti kayıtlarını betiklerin yanına yazar.
- Kararlı bir sistem. Bilgisayarınız kendiliğinden çöküyorsa önce onu çözün; bu sorunu doğuran şey zaten yarıda
  kesilen bir yazmaydı.

### 1. Resmi firmware imajını edinin

Firmware Gigabyte'a aittir ve bu depoda **yoktur**. IT5701/IT5702 güncelleme aracını kartınızın gigabyte.com
sayfasındaki *Support → Utility* bölümünden indirin (yazıldığı sırada:
`mb_utility_GBTIT5701-5702Update_v1.0.1.4.zip`) ve açın. **Çalıştırmayın.**

Pakette her kart ailesi için bir `.bin` vardır. Z790 AORUS XTREME (rev. 1.0) için bu dosya
`5702_V1.10.2_700S_XTREME_MCU1.bin`. Denetleyin:

```powershell
Get-FileHash .\5702_V1.10.2_700S_XTREME_MCU1.bin -Algorithm SHA256
```

Beklenen: `A5843456870C4C4142DEBE87952FDC4E2EF6D46ABE36E65ED9D2B103C8D7FC5F`.

Başka bir kart için doğru imajı seçmek size kalır. İki şey yardımcı olur: `install.ps1` verdiğiniz imajın ürün
dizgisini ve firmware kodunu yazdırır; `flash.ps1` ise çipinizde duran başlık imajla uyuşmuyorsa yazmayı reddeder.
Denenmiş olandan farklı bir imaj yalnızca `-AllowUntestedImage` ile kabul edilir.

### 2. Tam güç kesme

Bilgisayarı kapatın, PSU anahtarını kapatın (ya da fişi çekin) ve karttaki bütün bekleme LED'leri sönene kadar
bekleyin. Sonra normal açın. Çip ancak bundan sonra güvenilir biçimde yanıt verir.

### 3. Tanılama (salt okunur)

GCC / RGB Fusion'ı ve öteki RGB ya da izleme araçlarını kapatın, sonra normal (yönetici olmayan) bir PowerShell'de:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\diagnostics\probe-checksum.ps1
```

Tek bayt (`FA`) gönderir ve tek bayt okur.

| Sonuç | Anlamı |
|---|---|
| `checksum BAD (EE)` | Burada anlatılan durumun aynısı. Devam edin. |
| `checksum GOOD (00)` | Firmware sağlam; çip başka bir nedenle yükseltme modunda. Bu rehber kapsamıyor. |
| `nothing answers` | Çip sessiz (tam güç kesmeyi yineleyin), ya da normal çalışıyor (o zaman USB aygıtı vardır), ya da kartınız başka bir hat/adres kullanıyor. |
| `bus I2C1 not found` | Hat sisteminizde kullanıcı kipine açılmamış. Betik gördüğü hatları listeler. |

Bu adımdan sonra devam etmeden önce bir kez daha tam güç kesme yapın.

### 4. Açılış yazıcısını kurun

**Yönetici** PowerShell'de:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\boot-flasher\install.ps1 -Mode write -ImagePath "C:\yol\5702_V1.10.2_700S_XTREME_MCU1.bin" -DisableGpu
```

Olanlar:

- İmaj denetlenir (boyut, iç sağlama toplamı, SHA-256).
- Küçük bir hizmet programı, Windows'la gelen C# derleyicisiyle `service.cs` dosyasından derlenir.
- Dosyalar `C:\Program Files\It5702Recovery` klasörüne kopyalanır ve `It5702Recovery` hizmeti oluşturulur
  (otomatik başlangıç, LocalSystem).
- `-DisableGpu` verildiyse NVIDIA/AMD kart Aygıt Yöneticisi'nde devre dışı bırakılır. Ekran bir an kararır ve düşük
  çözünürlükte geri gelir; bir pencere **Evet**'e basmanızı ister. 60 saniye içinde yanıt vermezseniz (çünkü bir şey
  göremiyorsunuzdur) kart geri açılır ve hiçbir şey kurulmaz.

Bu noktada çipe henüz hiçbir şey yazılmamıştır.

İsteğe bağlı prova: `install.ps1 -Mode probe -ImagePath … -StartNow` yalnızca sağlama sorgusunu hizmet üzerinden,
SYSTEM hesabıyla çalıştırır ve sonucu `flash_log.txt` dosyasına yazar. Hizmet yolunun sisteminizde çalıştığını
doğrular.

### 5. Tam kapatma, tam güç kesme, açılış

```powershell
shutdown /s /t 0
```

Başlat menüsü yerine bu komutu kullanın: Hızlı Başlatma açıkken Başlat menüsü gerçek bir kapatma yapmaz. Sonra PSU
anahtarını kapatın, bekleme LED'leri sönene kadar bekleyin, açın ve bilgisayarı başlatın. Her zamanki gibi oturum
açın. Masaüstü yaklaşık bir dakika düşük çözünürlükte kalır, sonra ekran kartı kendiliğinden geri açılır.

### 6. Sonucu okuyun

`boot-flasher\flash_log.txt` ve `boot-flasher\service_log.txt`. `service_log.txt` dosyasının son satırlarında çıkış
kodu yazar:

| Kod | Anlamı | Ne yapmalı |
|---|---|---|
| 0 | Tamam. Çip sağlama toplamını `00` bildirdi ve sıfırlandı. | 7. adıma geçin. |
| 2 | Çip yanıt vermedi. Hiçbir şey yazılmadı. | Tam güç kesme ve yeniden açılış. Hizmet toplam 3 açılışa kadar kendiliğinden yeniden dener. |
| 3 | Çip yarıda sustu. İlerleme kayıtlı. | Tam güç kesme ve yeniden açılış; kalan sektörlerle sürer. |
| 4 | Güvenlik durdurması: riskli sektörlerden önce hat hatası görüldü. | Tam güç kesme ve yeniden açılış. |
| 1 | Başka bir hata. | `flash_log.txt` dosyasını okuyun. Körü körüne yeniden denenmez. |

Hizmet 3 denemeden ya da başarıdan sonra kendini devre dışı bırakır. Üç yeni deneme için 4. adımdaki kurulum
komutunu yeniden çalıştırın.

Ekran kartı hâlâ kapalıysa (yeniden deneme beklenirken bilerek kapalı bırakılır) `boot-flasher\enable-gpu.cmd`
dosyasını çalıştırın.

### 7. Doğrulayın

```powershell
Get-PnpDevice -PresentOnly | Where-Object InstanceId -match 'VID_048D&PID_5702'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\diagnostics\query-rgb-usb.ps1
```

İlk komut USB aygıtlarını yeniden listelemelidir. İkincisi her denetçiden USB üzerinden ürün dizgisini ister;
denenen kartta ikisi de `IT5702-Z490XE   V1.10.2.0` yanıtını verdi. Sonra GCC / RGB Fusion'ı açıp karta bakın.
(`query-rgb-usb.ps1 -ColorTest` üretici yazılımı olmadan bütün bölgeleri kırmızı, yeşil, mavi yapar; yazıldı ama
gerek kalmadığı için hiç çalıştırılmadı, yani denenmemiştir.)

Bir kez daha yeniden başlatın: yazıcının hizmet olarak durduramayıp süreç olarak kapatmak zorunda kaldığı yardımcı
programlar ancak yeniden başlatmayla geri gelir.

### 8. Temizlik

Yönetici PowerShell'de:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\boot-flasher\uninstall.ps1
```

Hizmeti ve `C:\Program Files\It5702Recovery` klasörünü kaldırır. Sonrasında, bir nedeniniz yoksa üreticinin
firmware güncellemesini yeniden **çalıştırmayın**.

## Riskler

- **Boot bloğu.** Çipin silme komutunda, boot bloğu kodunda adres denetimi yok. `0x0000–0x1FFF` aralığına düşen
  bir silme yükseltme kodunu yok eder ve çip yazılımla kurtarılamaz hale gelir. `flash.ps1` içindeki önlemler: her
  silme/yazma adresi gönderilmeden hemen önce doğrulanır; yalnızca `0x2000–0x1F7FF` adreslenir; adresi bir boot
  bloğu adresinden tek bit farklı olan sektörlere (`0x10000–0x11FFF`), o oturumda herhangi bir hat hatası
  görüldüyse yazılmaz. Benzetimi yapılan bütün hata senaryolarında boot bloğu değişmeden kaldı. Gerçek donanımda
  bu bir kez sınandı.
- **Sistem çökmesi.** Yukarıya bakın. Yazma için harici ekran kartını kapatın (`-DisableGpu`) ve önce işlerinizi
  kaydedin.
- **Kapatılan yazılımlar.** Yazıcı açılışta uzun bir RGB, sensör, overlay ve güncelleme hizmeti listesini durdurur
  (`flash.ps1` dosyasının başındaki iki kalıp listesi) ve hizmetleri sonra geri başlatır. Listeleri gözden geçirin;
  açılışta çalışması gereken bir şey varsa çıkarın.
- **Yanlış imaj.** Başka bir kartın imajının yazılmasını yalnızca başlık karşılaştırması ve sizin dikkatiniz önler.
- **Olası bir yan etki.** Ekran kartı geri açıldıktan yaklaşık 10 dakika sonra deneme sistemi
  `DRIVER_POWER_STATE_FAILURE (0x9F)` ile çöktü; döküm RGB denetçisini değil Intel dahili grafik sürücüsünü
  gösterdi. Aynı çökme daha sonra sıradan bir açılışta da yinelendi, yani büyük olasılıkla ilgisizdir — ama
  dışlanamadığı için burada anılıyor.

## Bir şey ters giderse

| Durum | Ne yapmalı |
|---|---|
| Kurulum adımından sonra siyah ekran | 60 saniye bekleyin; kart kendiliğinden geri açılır. |
| Açılıştan sonra ekran kartı hâlâ kapalı | `boot-flasher\enable-gpu.cmd` ya da Aygıt Yöneticisi'nden etkinleştirin. |
| Çip artık yanıt vermiyor | Tam güç kesme. Yeniden başlatmak yetmez. |
| Vazgeçmek istiyorsunuz | `uninstall.ps1`. Hizmet açılışta yazma kipinde çalışmadıkça çipe hiçbir şey olmaz. |
| Hizmet her açılışta çalışmayı sürdürüyor | Sürdüremez: başarıdan ya da üçüncü denemeden sonra kendini devre dışı bırakır. |

## Araç nasıl çalışıyor

- `boot-flasher/service.cs` — en yalın haliyle bir Windows hizmeti. *Başlıyor* durumunda kaldığı sürece hizmet
  yöneticisi ilerlemez; bu da yazıcıya açılışın başında sakin bir pencere verir. `flash.ps1` dosyasını başlatır,
  sonra *çalışıyor* bildirir, açılış sonrası adımı çalıştırır ve kendini durdurur.
- `boot-flasher/flash.ps1` — yazıcı. `Windows.Devices.I2c` üzerinden `I2C1` / `0x5B`'yi açar, çipe sağlama
  durumunu sorar, çipteki başlığı imajla karşılaştırır, sektör sektör yazıp doğrular, her sektörden sonra ilerlemeyi
  kaydeder, sağlamayı yeniden sorar ve çipi yalnızca `00` bildirirse sıfırlar. Çalıştığı sırada hizmet yöneticisi
  kilitli olduğundan o aşamada WMI/CIM kullanmaz ve hizmet başlatmaz. İçinde benzetimli bir çip de vardır
  (`-Simulate`).
- `boot-flasher/install.ps1`, `uninstall.ps1`, `enable-gpu.*` — kurulum, kaldırma, ekran kartını elle geri açma.
- `diagnostics/probe-checksum.ps1` — salt okunur sağlama sorgusu.
- `diagnostics/query-rgb-usb.ps1` — geri gelen denetçiden USB HID üzerinden sürümünü ister.
- `tests/run-simulation.ps1` — yazıcıyı benzetimli çipe karşı 7 senaryoda çalıştırır (temiz çalışma, çipin susması,
  okuma gürültüsü, ek bozulma, erken ve geç hat hatası, çipin baştan sessiz olması) ve sonucun imajla aynı olduğunu,
  boot bloğunun değişmediğini denetler.

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-simulation.ps1 -ImagePath "C:\yol\imaj.bin"
  ```

## Neler doğrulandı, neler doğrulanmadı

- Kurtarmanın kendisi bir kez, bu betiklerin iletileri ve dosya adları Türkçe olan özgün sürümüyle yapıldı. Burada
  yayımlanan sürümler İngilizceye çevrildi, yeniden adlandırıldı ve iki yerde karta bağımlılıktan kurtarıldı (imaj
  yolu artık parametre; denenen imaj artık koda gömülü değil).
- Bu değişiklikten sonra: 7 benzetim senaryosunun hepsi geçiyor, hizmet derleniyor ve deneme sisteminde yoklama
  kipinde kurulum → kaldırma çalıştırıldı. Çevrilmiş betikler gerçek bir çipe **yazmadı**, çünkü eldeki tek brick
  olmuş çip zaten onarılmıştı.
- Z790 AORUS XTREME dışındaki kartlar, IT5701 çipleri, başka hat adları ve başka imajlar denenmedi.
- Önceki denemelerde çipin tam olarak neden sustuğu ve I2C trafiğinin PCIe yuvasını nasıl etkilediği bilinmiyor.

## Seçenekler

Yazılım yolu kapalıysa (örneğin boot bloğu gitmişse) ITE denetçileri donanımsal hata ayıklama arayüzünden
programlanabilir. RP2040 tabanlı iki açık kaynak programlayıcı var:
[raczzoli/spark](https://github.com/raczzoli/spark) ve
[JohnDoe150489/I2C-Pico-USB-ITE-EC-prog](https://github.com/JohnDoe150489/I2C-Pico-USB-ITE-EC-prog). İkisi de
burada denenmedi ve bu kartın pin dizilimi bulunamadı.

## Emeği geçenler ve lisans

Tanılama ve betikler, etkilenen makinede Anthropic'in kodlama aracı Claude Code ile yapılan bir oturumda
geliştirildi; donanıma dokunan her adımı kartın sahibi onayladı.

Betikler ve belgeler: [MIT Lisansı](LICENSE). Firmware imajları ve üreticinin güncelleme aracı sahiplerine aittir
ve bu deponun parçası değildir.
