# WUpdate Offline

Kapalı ağlarda Windows Update yönetimi için iki bölgeli (online/offline) PowerShell tabanlı çalışma akışı.

Bu depo, Active Directory istemcilerinden WinRM/PSRemoting ile kurulu güncelleme envanteri alır, online makinede Microsoft WSUS/Update Catalog kaynağından oluşturulan güncelleme veritabanı ile karşılaştırır, sadece eksik paketler için indirilecek bir manifest üretir ve indirilen paketlerin kapalı ortama taşınıp zamanlanmış kurulumunu sağlar.

## Mimari

1. **Online taraf**
   - Microsoft Update Catalog / WSUS export kaynaklarından güncel paket veritabanı hazırlanır.
   - Offline taraftan gelen `scan-results.json` dosyası analiz edilir.
   - Her bilgisayar için eksik KB/MSU/CAB paketlerini içeren `download-manifest.json` üretilir.
   - Manifestteki paketler indirilir ve `offline-bundle` klasörü kapalı ortama aktarılır.

2. **Offline taraf**
   - Yönetim sunucusu AD bilgisayarlarını tarar.
   - Kurulu hotfix listesi ve işletim sistemi bilgileri PSRemoting ile toplanır.
   - Online tarafın ürettiği paketler içeri alınır.
   - Admin, hedef bilgisayarlar için kurulum zamanını ve erteleme süresini belirler.
   - Uzak bilgisayarlarda SYSTEM yetkisiyle zamanlanmış görev oluşturulur.

## Hızlı başlangıç

### wsusscn2.cab indirme

```powershell
.\scripts\Update-WsusScanCab.ps1 -OutputPath .\data\wsusscn2.cab
```

### Offline envanter taraması

```powershell
Import-Module .\src\WUpdateOffline.psm1
Invoke-WuoOfflineScan -ComputerName (Get-ADComputer -Filter * | Select-Object -ExpandProperty Name) -WsusScanCabPath .\data\wsusscn2.cab -OutputPath .\data\outgoing\scan-results.json
```

### Online manifest üretimi

```powershell
Import-Module .\src\WUpdateOffline.psm1
New-WuoDownloadManifest -ScanResultPath .\data\incoming\scan-results.json -OutputPath .\data\outgoing\download-manifest.json
```

### Paket indirme

```powershell
.\scripts\New-OfflineBundle.ps1 -ManifestPath .\data\outgoing\download-manifest.json -BundlePath .\data\outgoing\offline-bundle
```

### Offline zamanlanmış kurulum

```powershell
Import-Module .\src\WUpdateOffline.psm1
Install-WuoOfflineBundle -BundlePath .\data\incoming\offline-bundle -ComputerName PC001,PC002 -InstallAt '2026-07-01T22:00:00' -DeferHours 8
```

## Web arayüzü

Flask tabanlı yönetim paneli `webapp/` altında yer alır. Panel dashboard, client envanteri, KB bazlı raporlar, iş geçmişi ve komut merkezi ekranları sunar. Windows IIS arkasında reverse proxy ile veya Linux üzerinde Waitress ile çalıştırılabilir. Kurulum ayrıntıları için `docs/web-ui.md` dosyasına bakın.

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
python -m flask --app webapp run --host 0.0.0.0 --port 8080
```

## Güncelleme veritabanı formatı

`data/updates-db.example.json` örnek dosyası, desteklenen şemayı gösterir. Online makinede bu dosya WSUS export, Microsoft Update Catalog araması veya kurumun onaylı paket listesi ile doldurulabilir.

## Gereksinimler

- PowerShell 5.1+ veya PowerShell 7+
- Offline yönetim sunucusunda WinRM/PSRemoting erişimi
- AD sorguları için RSAT Active Directory modülü (isteğe bağlı; bilgisayar listesi elle de verilebilir)
- Uzak kurulum için yerel admin/domain admin yetkisi
- İsteğe bağlı: PSWindowsUpdate 2.2.1.5 modülü

## Güvenlik notları

- Paketler online tarafta indirildikten sonra hash doğrulaması yapılır.
- Offline kurulum görevi sadece admin tarafından oluşturulur.
- Üretimde HTTPS, imzalı script ve kurum içi kod imzalama politikası önerilir.
