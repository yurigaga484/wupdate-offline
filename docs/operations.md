# Operasyon akışı

## 0. wsusscn2.cab indirme

Online sunucu `Update-WsusScanCab.ps1` ile Microsoft fwlink adresinden en güncel `wsusscn2.cab` dosyasını indirir ve imzasını doğrular. Web arayüzündeki "wsusscn2.cab İndir / Güncelle" butonu aynı işlemi başlatır.

## 1. Offline tarama

Yönetim sunucusunda domain admin veya yetkili lokal admin hesabı ile `Invoke-WuoOfflineScan` çalıştırılır. Komut, hedeflere `wsusscn2.cab` dosyasını kopyalar, WUA offline scan API ile eksik security update listesini çıkarır, ayrıca `Get-HotFix` ve `Win32_OperatingSystem` verisini toplar; sonuçlar online ortama taşınacak JSON dosyasına yazılır.

## 2. Online karşılaştırma

`New-WuoDownloadManifest`, varsayılan olarak tarama sonucundaki WUA/wsusscn2 eksik update listesini kullanır. İstenirse kurumun onaylı Microsoft WSUS/Update Catalog `updates-db.json` dosyası da verilebilir.

## 3. Bundle hazırlama

`New-OfflineBundle.ps1`, manifestteki benzersiz indirme URL'lerini indirir, SHA-256 doğrulaması yapar ve offline ortama taşınacak klasörü üretir.

## 4. Offline dağıtım

`Install-WuoOfflineBundle`, bundle içeriğini hedef bilgisayarlara kopyalar ve belirtilen kurulum zamanında çalışacak `WUpdateOfflineInstall` adlı zamanlanmış görevi oluşturur. `DeferHours`, kurulum scriptinin başlamadan önce bekleyeceği maksimum erteleme süresidir.

## PSWindowsUpdate kullanımı

PSWindowsUpdate modülü kuruluysa, kurum politikası izin verdiğinde offline kurulum scripti genişletilerek `Get-WindowsUpdate`, `Save-WindowsUpdate` veya `Install-WindowsUpdate` akışlarıyla entegre edilebilir. Bu depodaki varsayılan akış, kapalı ağda internet gerektirmeyen MSU/CAB kurulumunu hedefler.
