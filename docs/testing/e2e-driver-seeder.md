# Изолирани E2E Driver профили

`tool/seed-city6-e2e-drivers.ps1` е test-only seeder за оригиналния локален
PostgreSQL клъстер с system identifier `7707046228970630676`.

По подразбиране скриптът прави само dry-run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tool\seed-city6-e2e-drivers.ps1
```

Credential-store проверки за missing, unreadable, incompatible и валиден DPAPI
XML файл могат да се изпълнят изолирано, без PostgreSQL връзка или промени в
постоянния secret store:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tool\seed-city6-e2e-drivers.ps1 -SelfTest
```

Той проверява физическия data directory, `pg_controldata`, `pg_ctl`, PID-а на
postmaster, единствения loopback listener и чрез read-only PostgreSQL
транзакция — адреса, порта, базата, ролята, системния идентификатор,
схемата, ограниченията и правата. Системният идентификатор се проверява и
през същата DB сесия, която ще използва транзакционния seeder, за да откаже
връзка, ако listener-ът бъде сменен между локалната preflight проверка и DB
операцията.
Фиксираната цел е `127.0.0.1:5433`, `city6_test`, `city6_test_runner`. Не се
използват стандартни или production connection strings и няма fallback.

Изричният `-Apply` режим първо изпълнява същия dry-run. Ако DB профилите липсват
и няма локален credential файл, тогава генерира две независими случайни пароли
и ги записва като DPAPI `SecureString` стойности извън repository в:

`%LOCALAPPDATA%\City6\secrets\city6_test_driver_profiles\driver_credentials.xml`

Файлът не се презаписва. Невалиден, нечитаем или несъвместим файл води до отказ.
Ако DB записи съществуват без credential файла, seeder-ът също отказва и не
генерира нови пароли. При DB грешка DPAPI файлът се запазва за безопасен retry.
Паролите преминават към Dart процеса само в environment variables; не са
command-line arguments и не се отпечатват. В PostgreSQL се записват bcrypt
hash-ове.

След одобрено създаване на профилите собственикът може да отвори локалния
Windows Forms прозорец:

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tool\show-city6-e2e-driver-credentials.ps1
```

Инструментът чете само фиксирания DPAPI файл за двата E2E Driver профила.
Паролите остават скрити, докато собственикът натисне `Reveal` за съответния
username. Натискайте `Reveal` само локално, когато няма активно screen sharing,
екранен запис или друго заснемане. Не правете screenshots и не създавайте
текстови копия; пазете credentials само в съществуващия защитен DPAPI файл.
Те се показват само в локалния прозорец; скриптът не ги отпечатва,
не ги записва във файл и не ги поставя в clipboard. При липсващ файл прозорецът
съобщава, че credentials още не са създадени. При грешен Windows user context,
невалиден файл или неуспешно DPAPI декриптиране се отказва без промяна на файла.
За DPAPI тестовете без постоянни credentials използвайте:

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tool\show-city6-e2e-driver-credentials.ps1 -SelfTest
```

Очакваните Driver ID-та са тези от allowlist-а на тестовия penalty reset tool;
username-ите са `CITY6_E2E_DRIVER_1` и `CITY6_E2E_DRIVER_2`. Автомобилите имат
отделни test-only ID и synthetic plate стойности. Seeder-ът не създава смени,
GPS позиции, queue states, оферти, санкции или Passenger записи. Нормалният
shift-start и `/driver/location` поток създават operational състоянието по-късно.

Не използвайте `--apply` в Dart tool директно. Поддържаният вход е PowerShell
wrapper-ът, който проверява DPAPI store и cluster identity. Първоначалното
разработване и dry-run не изпълняват `-Apply` и не създават профили.
