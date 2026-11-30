# Изолирани Passenger SMS E2E тестове

Тази процедура използва единствено оригиналния PostgreSQL 18 test cluster:

- data directory: `%LOCALAPPDATA%\City6\postgresql\city6_test_5433_completed_20261112\data`
- system identifier: `7707046228970630676`
- PostgreSQL endpoint: `127.0.0.1:5433`, база `city6_test`, роля `city6_test_runner`
- Backend endpoint: `127.0.0.1:8082`, bind address `127.0.0.1`
- SMS provider: Mock; Twilio variables are removed by the launcher.

Не използвайте `start-city6.ps1` за тази процедура. Той е production launcher
за `city6:5432`. Тестовият launcher задава отделно и изрично всички DB, SMS,
JWT и port настройки и отказва старт при несъвпадение. Той никога не използва
production secret store или автоматичен fallback към порт 5432.

## Еднократно създаване на локалните тестови секрети

От PowerShell в Backend repository изпълнете:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tool\initialize-city6-test-backend-secrets.ps1
```

Скриптът генерира криптографски случайни тестови ключове, включително отделен
Driver JWT ключ, и запазва стойностите като DPAPI-защитени `SecureString` полета
в `%LOCALAPPDATA%\City6\secrets\city6_test_backend\passenger_sms_e2e.xml`.
Съществуващ файл никога не се презаписва. PostgreSQL runner password остава в
съществуващия защитен файл `city6_test_runner.secret`; production secret-ите не
се зареждат.

## Локално добавяне на Google Maps ключ

За маршрутните E2E сценарии собственикът трябва еднократно да добави
сървърния Google Maps API ключ в същия DPAPI store. Въведете го само в
скритата PowerShell подкана; не го поставяйте в команда, аргумент, clipboard,
файл или Git:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tool\set-city6-test-google-maps-key.ps1
```

Скриптът приема само съществуващия фиксиран E2E store, проверява DPAPI
достъпа и ACL за текущия Windows потребител и SYSTEM, запазва останалите
тестови тайни и създава криптиран backup преди атомарната подмяна. При липса
на store или несъвместим формат отказва да продължи. Launcher-ът отказва старт,
ако защитеният Google ключ липсва или е невалиден; няма заместител и няма
fallback към production конфигурация.

В Google Cloud проекта трябва да са активирани **Routes API**, **Geocoding API**
и **Places API (New)**: Backend използва Routes за изчисление, Geocoding за
адреси/reverse geocoding и Places autocomplete за предложения. Ключът е само
за сървъра: приложете API restrictions само към тези три API услуги, включете
billing според настройките на проекта и задайте ниски приложими дневни квоти.
Препоръчителното application restriction за web service ключ е IP address
restriction към публичния изходящ IP на този компютър, ако е стабилен. Това е
публичният egress IP, от който Google вижда заявките — не `127.0.0.1`,
`10.0.2.2` или Android package/referrer. Не използвайте този ключ в Passenger
или Driver приложение и не го споделяйте с production.

## Стартиране и спиране

Оригиналният PostgreSQL test cluster трябва вече да работи на loopback 5433.
Стартирайте Backend в отделен видим PowerShell прозорец:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -NoExit -File .\tool\start-city6-test-backend.ps1
```

Launcher-ът сверява system identifier, `postmaster.pid`, listener адреса,
database identity, роля, миграционните обекти 027/028, test-only секретите и
свободния порт 8082 преди старта. При несъвпадение отказва; не поправя базата
и не променя Passenger профили. Самият Backend е bind-нат към `127.0.0.1`.

За нормално спиране натиснете **Ctrl+C в същия видим прозорец**. Не използвайте
`Stop-Process` и не спирайте PostgreSQL или Backend на порт 8080.

След добавяне/смяна на ключа работещият процес не се променя автоматично.
Собственикът трябва да натисне Ctrl+C в прозореца на тестовия launcher и после
да изпълни командата за стартиране по-горе отново; launcher-ът зарежда ключа
от DPAPI при старта. Тази процедура не спира PostgreSQL или Backend на порт 8080.

## Mock OTP за конкретен challenge

Потвърдете SMS заявката от приложението към `/passenger/phone-verifications`,
след което използвайте върнатия `challengeId` в отделен PowerShell прозорец:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tool\show-city6-test-sms-code.ps1 <challengeId>
```

Wrapper-ът зарежда само test-only Mock и PostgreSQL credentials; Dart helper
потвърждава `city6_test`, `city6_test_runner`, loopback и порт 5433. OTP се
показва само в този локален терминал. Той не се записва в Backend логове или
Git и няма публичен debug endpoint.

За Android Emulator използвайте стандартния host alias към машината:
`http://10.0.2.2:8082`. Не използвайте LAN IP на компютъра; Backend умишлено
слуша само на loopback и не е публикуван към външните интерфейси.
