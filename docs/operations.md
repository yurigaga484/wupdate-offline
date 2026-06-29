# Operasyon akışı

## 1. Offline tarama

Yönetim sunucusunda domain admin veya yetkili lokal admin hesabı ile `Invoke-WuoOfflineScan` çalıştırılır. Komut, hedeflerde `Get-HotFix` ve `Win32_OperatingSystem` verisini toplar; sonuçlar online ortama taşınacak JSON dosyasına yazılır.

## 2. Online karşılaştırma

Online makine, Microsoft WSUS/Update Catalog kaynaklarından hazırlanmış `updates-db.json` dosyasını kullanır. `New-WuoDownloadManifest`, her bilgisayarın ürün, mimari, build ve kurulu KB listesine göre eksik güncellemeleri hesaplar.

## 3. Bundle hazırlama

`New-OfflineBundle.ps1`, manifestteki benzersiz indirme URL'lerini indirir, SHA-256 doğrulaması yapar ve offline ortama taşınacak klasörü üretir.

## 4. Offline dağıtım

`Install-WuoOfflineBundle`, bundle içeriğini hedef bilgisayarlara kopyalar ve belirtilen kurulum zamanında çalışacak `WUpdateOfflineInstall` adlı zamanlanmış görevi oluşturur. `DeferHours`, kurulum scriptinin başlamadan önce bekleyeceği maksimum erteleme süresidir.

## PSWindowsUpdate kullanımı

PSWindowsUpdate modülü kuruluysa, kurum politikası izin verdiğinde offline kurulum scripti genişletilerek `Get-WindowsUpdate`, `Save-WindowsUpdate` veya `Install-WindowsUpdate` akışlarıyla entegre edilebilir. Bu depodaki varsayılan akış, kapalı ağda internet gerektirmeyen MSU/CAB kurulumunu hedefler.
