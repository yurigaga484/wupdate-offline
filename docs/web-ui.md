# Web arayüzü kurulumu

Web arayüzü Flask tabanlıdır ve aynı kod tabanı Windows IIS arkasında veya Linux üzerinde çalışabilir. Panel, PowerShell modülünü sunucu tarafında çalıştırır; bu nedenle offline komut gönderecek sunucuda domain admin veya yetkili servis hesabı kullanılmalıdır.

## Özellikler

- Dashboard: taranan client sayısı, eksik güncelleme sayısı, başarısız iş sayısı ve en riskli client listesi.
- Client envanteri: ürün, build, mimari, kurulu KB sayısı, eksik KB sayısı ve son tarama zamanı.
- Raporlar: KB bazında etkilenen client sayısı ve ürün kırılımı.
- Komut merkezi: Microsoft `wsusscn2.cab` indirme/güncelleme, tarama, manifest üretimi, online bundle indirme ve offline zamanlı dağıtım işlemlerini web formundan başlatma.
- İş kayıtları: çalıştırılan komut, stdout, stderr, return code ve zaman damgaları SQLite veritabanına kaydedilir.

## Yerel çalıştırma

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
python -m flask --app webapp run --host 0.0.0.0 --port 8080
```

Linux üzerinde aktivasyon komutu `source .venv/bin/activate` şeklindedir.

## Windows IIS yayınlama

1. Sunucuya Python 3.11+ kurun.
2. Repo klasöründe sanal ortam oluşturup `pip install -r requirements.txt` çalıştırın.
3. IIS üzerinde Application Pool kimliğini WinRM/SMB erişimi olan bir servis hesabı yapın.
4. IIS URL Rewrite + ARR ile `http://127.0.0.1:8080` adresine reverse proxy tanımlayın.
5. Uygulamayı servis olarak çalıştırmak için NSSM veya Windows Service Wrapper kullanın:

```powershell
.\.venv\Scripts\waitress-serve.exe --listen=127.0.0.1:8080 webapp.wsgi:application
```

## Linux yayınlama

Linux sunucu yalnızca online taraf veya raporlama için önerilir. Offline clientlara WinRM/SMB komut göndermek için Kerberos/PowerShell remoting ayrıca yapılandırılmalıdır.

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
waitress-serve --listen=0.0.0.0:8080 webapp.wsgi:application
```

## Güvenlik

- `WUO_SECRET_KEY` ortam değişkenini üretimde benzersiz bir değer yapın.
- Paneli IIS/NGINX üzerinde TLS ve kurum SSO/Windows Authentication arkasına alın.
- Servis hesabına sadece gerekli OU ve admin yetkilerini verin.
- `data/wuo-web.sqlite3` dosyasını yedekleyin; bu dosya rapor ve iş geçmişini tutar.
