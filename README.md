# usbkey — USB-флешка как физический ключ для Arch Linux и Windows

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: Arch Linux](https://img.shields.io/badge/platform-Arch%20Linux%20%2F%20Omarchy-1793d1.svg)](https://archlinux.org/)
[![Platform: Windows 10/11](https://img.shields.io/badge/platform-Windows%2010%20%2F%2011-0078d4.svg)](https://www.microsoft.com/windows)

`usbkey` превращает обычную USB-флешку в физический ключ к компьютеру.
Поддерживаются два **отдельных профиля** с собственными ключами и
конфигурацией:

- **Arch Linux** — Omarchy, чистый Arch Linux и любые производные (EndeavourOS,
  CachyOS, Manjaro и т. п.) с systemd и LUKS2;
- **Windows 10/11** — отдельный профиль в каталоге `windows/`, со своими
  ключом, журналом, планировщиком задач и опциональной поддержкой BitLocker.

Профили не делят один ключ или конфигурацию: для Arch используется
`/etc/usbkey`, для Windows — `%ProgramData%\usbkey`. Удобнее всего держать для
каждой ОС свою флешку.

## Возможности

Для обеих платформ:

- **Загрузка / разблокировка диска ключом с флешки.** На флешке лежит
  случайный ключ-файл `usbkey.key`. В Linux он добавляется отдельным слотом в
  LUKS-заголовок; если флешка вставлена, диск открывается без пароля, если нет
  — загрузка ждёт флешку и затем спрашивает пароль шифрования диска. В Windows
  это делает опциональный BitLocker StartupKey (`-UseBitLocker`).
- **Блокировка при извлечении.** Вытащили флешку — графическая сессия/рабочий
  стол блокируется. Без проверенной флешки разблокироваться нельзя: в Linux
  пароль не принимается PAM-гейтом, в Windows агент пользователя немедленно
  блокирует рабочий стол снова.
- **Защита от обхода.** Сессия, запущенная без флешки (например, после ручного
  ввода пароля диска), блокируется сразу после появления.
- **Пароль после извлечения.** После извлечения следующая загрузка с
  вставленной флешкой не выполняет автологин: диск открывается ключом с
  флешки, но войти можно только по паролю пользователя. После одного
  успешного входа по паролю автологин возвращается.
- **Журнал на флешке.** Вставки и извлечения пишутся в `usbkey.log` на самой
  флешке и дублируются в системный журнал (Linux: `journalctl -t usbkey`;
  Windows: журнал приложений, источник `usbkey`). Вставка записывается сразу;
  извлечение — при следующей вставке с сохранённым временем извлечения, потому
  что в момент извлечения флешки уже нет.

> **Внимание:** `sudo usbkey enroll` в Linux и `usbkey.ps1 enroll` в Windows
> **стирают выбранную USB-флешку целиком**. Используйте заведомо ненужную
> флешку или сделайте резервную копию.

---

## Arch Linux (Omarchy, чистый Arch и производные)

### Что поддерживается

- **Initramfs:**
  - mkinitcpio с busybox-хуком `encrypt` — параметр
    `cryptkey=UUID=<USB>:vfat:/usbkey.key`;
  - mkinitcpio с systemd-хуком `sd-encrypt` — `rd.luks.key=<LUKS-UUID>=/usbkey.key:UUID=<USB>`,
    `rd.luks.options=<LUKS-UUID>=keyfile-timeout=20s`, при необходимости
    `rd.luks.name=<LUKS-UUID>=<mapper>`;
  - dracut (systemd-cryptsetup или shell-режим) — соответствующие
    `rd.luks.key`/`rd.luks.options` или `rd.luks.key=/usbkey.key:UUID=<USB>:UUID=<LUKS>`
    и `rd.luks.key.tout=3`; конфигурация модулей USB/vfat кладётся в
    `/etc/dracut.conf.d/50-usbkey.conf`.
  - Для mkinitcpio хук `usbkey-wait` автоматически вставляется перед `encrypt`
    или `sd-encrypt` и ждёт появления флешки до 20 секунд.
- **Загрузчики:**
  - Omarchy/Limine: `omarchy-boot-cmdline` и `omarchy-boot-rebuild`, если они
    установлены;
  - в остальных случаях — generic-правки: `/etc/cmdline.d/50-usbkey.conf` (если
    есть `/etc/cmdline.d`) или `/etc/kernel/cmdline`;
    `/etc/limine-entry-tool.d/usbkey.conf` либо статический `/boot/limine.conf`;
    GRUB (`/etc/default/grub`, затем `grub-mkconfig`); systemd-boot
    (`/boot/loader/entries/*.conf` или `/efi/loader/entries/*.conf`).
  - Пересборка: `mkinitcpio -P` или `dracut --force --regenerate-all`, плюс
    `grub-mkconfig` / `limine-update` при наличии.
- **Вход и блокировка:** PAM-гейт добавляется ко всем существующим сервисам из
  списка: Omarchy (`omarchy-lock-password`, `omarchy-login`,
  `omarchy-lock-fingerprint`), `greetd`, `sddm`, `sddm-autologin`,
  `gdm-password`, `gdm-autologin`, `gdm-fingerprint`, `gdm-smartcard`,
  `lightdm`, `lightdm-autologin`, `ly`, `cosmic-greeter`, `regreet`, а также
  экраны блокировки `swaylock`, `hyprlock`, `i3lock`, `waylock`, `gtklock`,
  `xscreensaver`, `xfce4-screensaver`, `mate-screensaver`,
  `cinnamon-screensaver`, `gnome-screensaver`, `kscreenlocker`. Сервис
  `/etc/pam.d/login` (TTY) намеренно **не** закрывается — это аварийный вход.
- **Автологин:** Omarchy/greetd, обычный greetd (`[initial_session]`), SDDM,
  GDM, LightDM. Учитывается только активный display manager; для отключения на
  одну загрузку используются резервная копия и drop-in/правка конфигурации.
- **Блокировка сессии:** `omarchy-shell`, если он есть; иначе стандартный
  `loginctl lock-session` и проверка `LockedHint` (best effort для десктопов,
  не сообщающих состояние блокировки).

### Требования

- Arch Linux или производный дистрибутив с systemd;
- LUKS2 на корневом диске;
- один из initramfs: mkinitcpio (`encrypt`/`sd-encrypt`) или dracut;
- утилиты: `cryptsetup`, `parted`, `dosfstools` (`mkfs.vfat`), `util-linux`,
  `bash`, `systemd`; для своего загрузчика — соответствующие пакеты
  (`grub`, `limine`, `dracut` и т. п.);
- графический стек с PAM-сервисом входа/блокировки из списка выше. Если ни
  одного подходящего PAM-файла нет, `enroll` предупредит и пропустит PAM-гейт;
  блокировка через logind при этом останется, но гарантировать запрет входа без
  флешки на неизвестном десктопе нельзя.

`install.sh` ничего не форматирует и не меняет LUKS/PAM.

### Установка и включение (Arch)

```bash
git clone https://github.com/tmacsim12-cell/usbkey.git
cd usbkey
sudo ./install.sh          # /usr/local, /etc/initcpio, /etc/systemd
```

Вставьте флешку, содержимое которой не жалко, и выполните:

```bash
sudo usbkey enroll
```

`enroll`:

1. определит initramfs (`encrypt`, `sd-encrypt` или `dracut`) и LUKS-устройство
   корня;
2. найдёт USB-диск (если их несколько — попросит `--device /dev/sdX`);
3. покажет выбранное устройство и попросит ввести `ERASE`;
4. создаст GPT и FAT32-раздел с меткой `USBKEY`;
5. запишет 64 случайных байта в `/usbkey.key` и проверит контрольную сумму;
6. попросит пароль шифрования диска и добавит ключ новым слотом LUKS;
7. сохранит `/etc/usbkey/config` (UUID флешки, SHA-256, LUKS_DEV, LUKS_SLOT,
   LUKS_UUID, INITRAMFS_KIND, BOOT_PARAMS);
8. применит PAM-гейт, udev-правило, initramfs-хук/конфиг dracut, параметры
   ядра, включит systemd-сервисы и пересоберёт загрузочные образы.

При ошибке на любом шаге выполняется откат: добавленный слот LUKS удаляется,
PAM/udev/загрузочные правки отменяются, `/etc/usbkey` удаляется.

Проверка состояния:

```bash
sudo usbkey status
```

С вставленной флешкой должно быть:

```text
USB key now  : INSERTED (verified)
LUKS device  : /dev/sdXN, key slot 1 (enabled)
...
Next boot    : autologin (when the USB key is inserted)
```

### Команды (Arch)

| Команда | Что делает |
| --- | --- |
| `sudo usbkey enroll [--device /dev/sdX]` | Стирает USB-флешку, записывает ключ и включает все проверки |
| `sudo usbkey status` | Показывает UUID флешки, хеш ключа, слот LUKS, initramfs, PAM, systemd, загрузку |
| `sudo usbkey repair` | Переприменяет PAM, udev, initramfs/загрузочные параметры |
| `sudo usbkey repair --pam-only` | Только восстанавливает PAM-гейт (вызывается вотчером) |
| `sudo usbkey disable` | Отзывает LUKS-слот ключа, убирает проверки и пересобирает загрузку |

`disable` запросит пароль шифрования диска, удалит слот LUKS с ключом, удалит
PAM/udev/initramfs-правки, восстановит сохранённый автологин, отключит сервисы
и пересоберёт загрузочные образы. После этого флешку можно отформатировать.

### Проверка (Arch)

1. Перезагрузитесь с вставленной флешкой — диск должен открыться без ввода
   пароля (при включённом автологине откроется рабочий стол).
2. Нажмите `Super+L` — экран заблокируется. Введите пароль пользователя; с
   вставленной флешкой разблокировка должна пройти.
3. Вытащите флешку при открытом рабочем столе — экран заблокируется. Без
   флешки пароль приниматься не должен. Вставьте флешку обратно и введите
   пароль — разблокировка пройдёт.
4. Проверьте журналы:

   ```bash
   journalctl -t usbkey -n 20
   cat /run/media/$USER/USBKEY/usbkey.log   # путь зависит от автомонтирования
   ```

   Строки имеют вид `2026-12-28T12:34:56+03:00 INSERTED` и
   `2026-12-28T12:40:00+03:00 REMOVED`. Строка `REMOVED` появляется при
   следующей вставке флешки: время извлечения сохраняется в `/var/lib/usbkey/`
   и переносится на флешку при следующей вставке.
5. Перезагрузитесь с вставленной флешкой **после** её извлечения — диск
   откроется ключом с флешки, но автологин будет пропущен: экран входа
   попросит пароль пользователя. После входа следующий перезапуск с флешкой
   снова выполнит автологин без пароля.
6. Перезагрузитесь **без** флешки — через ~20 секунд появится обычный запрос
   пароля LUKS. После ввода пароля сессия откроется, но `usbkey-guard` сразу её
   заблокирует; разблокировать без флешки нельзя.

---

## Windows 10/11 (отдельный профиль)

Профиль лежит в `windows/` и не пересекается с Arch-профилем. Подробная
инструкция и предупреждения — в [`windows/README.md`](windows/README.md).

### Что поддерживается

- **Ключ и журнал на флешке:** `usbkey.key` (64 случайных байта) и
  `usbkey.log` в корне; проверка ключа по SHA-256 и серийному номеру тома.
- **Фоновый наблюдатель (SYSTEM, задача `usbkey-watch`):** опрашивает флешку,
  пишет `INSERTED`/`REMOVED` в `usbkey.log` и журнал приложений Windows
  (источник `usbkey`), при извлечении сохраняет метку времени в
  `%ProgramData%\usbkey\state\pending-removal`, снимает отметку присутствия и
  выставляет `require-password`.
- **Запрет работы без флешки (агент пользователя, задача
  `usbkey-user-agent`):** запускается при входе любого пользователя; пока
  проверенной флешки нет, постоянно блокирует рабочий стол (`LockWorkStation`),
  поэтому разблокироваться без флешки нельзя (после ввода пароля рабочий стол
  снова блокируется в течение долей секунды). С флешкой разблокировка обычная.
- **Пароль после извлечения (задачи `usbkey-pre` и
  `usbkey-first-login`):** при загрузке, если флешка была извлечена,
  `usbkey-pre` выключает автологин Windows (`AutoAdminLogon=0`, пароль
  временно убирается из Winlogon) и пишет маркер `gated`. После входа по
  паролю с вставленной флешкой SYSTEM-задача `usbkey-first-login` (запускается
  при входе) снимает требование и восстанавливает исходные параметры
  автологина. Резервная копия автологина хранится в
  `%ProgramData%\usbkey\state` с правами только SYSTEM и Administrators.
- **BitLocker (опционально, `-UseBitLocker`):** добавляет на флешку
  BitLocker StartupKey (`.BEK`) и защитник StartupKey для системного диска
  через `manage-bde`. Требуется уже включённый BitLocker с защитой (Windows Pro
  / Enterprise / Education). Если на диске остаётся TPM-защитник, компьютер
  всё ещё может загрузиться без флешки — для строгого требования USB нужно
  вручную удалить TPM-защитник, сохранив ключ восстановления.

### Установка (Windows)

Запустите **PowerShell от имени администратора**:

```powershell
git clone https://github.com/tmacsim12-cell/usbkey.git
cd usbkey
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
```

`install.ps1` копирует скрипты в `%ProgramData%\usbkey`, создаёт источник
журнала `usbkey` и регистрирует задачи `usbkey-pre` (при запуске, SYSTEM),
`usbkey-watch` (при запуске, SYSTEM), `usbkey-first-login` (при входе,
SYSTEM) и `usbkey-user-agent` (при входе пользователя, обычные права).

Затем вставьте отдельную флешку (она будет **полностью стёрта**; Windows
форматирует FAT32 только до 32 ГБ), посмотрите список дисков (`Get-Disk`) и
выполните в повышенной PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:ProgramData\usbkey\usbkey.ps1" enroll -DiskNumber 2
# или с BitLocker-разблокировкой диска:
powershell -ExecutionPolicy Bypass -File "$env:ProgramData\usbkey\usbkey.ps1" enroll -DiskNumber 2 -UseBitLocker
```

`enroll` проверит, что диск USB и не системный, спросит `ERASE`, создаст
FAT32-том `USBKEY`, запишет `usbkey.key` и `usbkey.log`, сохранит
`%ProgramData%\usbkey\config.json`, при необходимости добавит BitLocker
StartupKey и запустит наблюдатель.

Остальные команды (в повышенной PowerShell):

```powershell
$u = "$env:ProgramData\usbkey\usbkey.ps1"
powershell -ExecutionPolicy Bypass -File $u status
powershell -ExecutionPolicy Bypass -File $u repair
powershell -ExecutionPolicy Bypass -File $u disable
powershell -ExecutionPolicy Bypass -File .\windows\uninstall.ps1
```

`disable`/`uninstall.ps1` удаляет BitLocker StartupKey-защитник (если он был
записан), восстанавливает автологин, снимает задачи и удаляет
`%ProgramData%\usbkey`. Сама флешка не стирается.

### Проверка (Windows)

1. Вставьте флешку, выполните `status` — должно быть
   `USB key now  : INSERTED and verified`.
2. Вытащите флешку — рабочий стол заблокируется и будет блокироваться снова,
   если пытаться войти без неё. Вставьте флешку и войдите по паролю.
3. Перезагрузитесь с флешкой после извлечения — автологин будет пропущен,
   Windows попросит пароль. После входа с вставленной флешкой автологин
   вернётся на следующую загрузку.
4. Журналы: `<USB>:\usbkey.log`, `%ProgramData%\usbkey\usbkey.log` и
   `Get-WinEvent -LogName Application -ProviderName usbkey -MaxEvents 20`.

### Ограничения Windows

- **Проверено статически и офлайн-тестами** (`tests/test-windows.ps1` на
  PowerShell), но не на реальной машине с Windows в этом репозитории: перед
  использованием проверьте на тестовом ПК и обязательно сохраните ключ
  восстановления BitLocker и способ аварийного входа администратором.
- **Запрет разблокировки без флешки** реализован не отдельным credential
  provider, а агентом, который блокирует рабочий стол повторно. Между
  разблокировкой и повторной блокировкой возможна кратковременная задержка
  (менее секунды), в отличие от PAM-гейта в Linux.
- **BitLocker** доступен не во всех редакциях Windows (в Домашней — нет);
  `-UseBitLocker` требует заранее включённого шифрования и сохранённого ключа
  восстановления. Без TPM-защитника/StartupKey компьютер может обойти
  требование флешки; сторонние protectors не удаляются автоматически.
- **Извлечение при выключенном компьютере** обнаруживается только если на
  момент следующей загрузки флешки нет; вынуть и вставить её обратно за время
  выключенного ПК невозможно отличить от непрерывного присутствия.
- **Аварийный доступ:** безопасный режим/учётная запись администратора или
  офлайн-правка реестра/задач. Не теряйте флешку и пароль администратора.

---

## Безопасность и восстановление (общее)

- **Не теряйте флешку.** Ключ на ней — обычный файл; копия файла тоже открывает
  диск. Храните флешку отдельно от компьютера.
- **Пароль LUKS / BitLocker остаётся резервным входом.** Если флешка потеряна
  или сломана, Linux можно загрузить по паролю шифрования диска, войти через
  TTY (`Ctrl+Alt+F2`, не закрыт PAM-гейтом) и выполнить `sudo usbkey disable`.
  В Windows используйте ключ восстановления BitLocker и аварийный вход
  администратора.
- **TTY в Linux не защищён флешкой намеренно** — аварийный канал
  восстановления. Знающий пароль пользователя может им воспользоваться; это
  осознанный компромисс.
- **Состояние после извлечения в Linux** хранится в `/var/lib/usbkey/`
  (`0700 root:root`) и переживает перезагрузку. Резервная копия автологина
  (greetd/SDDM/GDM/LightDM) лежит там же; успешный вход по паролю на «закрытой»
  загрузке снимает требование и возвращает исходную конфигурацию.
- **Обновления в Linux.** `usbkey-pam-watch.path` следит за PAM-файлами
  поддерживаемых сервисов и при изменении запускает `usbkey repair --pam-only`.
  После крупных обновлений дистрибутива или загрузчика можно выполнить
  `sudo usbkey repair` вручную.
- **`usbkey-repair` пересобирает initramfs и загрузчик.** Убедитесь, что есть
  резервная копия загрузочных файлов; при ошибке `enroll` откатывает правки.
- **Флешка хранит ключ и журнал событий.** Ключ-файл не шифруется; журнал
  содержит только время вставок/извлечений и не является секретом.

Полная модель угроз и аргументация — в [`docs/DESIGN.md`](docs/DESIGN.md).
О найденных уязвимостях — см. [`SECURITY.md`](SECURITY.md).

## Диагностика (Arch Linux)

```bash
sudo usbkey status
sudo /usr/local/lib/usbkey/usbkey-check; echo "PAM check rc=$?"
systemctl status usbkey-pam-watch.path usbkey-guard.service usbkey-pre.service usbkey-first-login.service usbkey-udev.service
journalctl -t usbkey -n 50
journalctl -u usbkey-udev.service -u usbkey-guard.service -u usbkey-pre.service -u usbkey-first-login.service -n 50
```

- **Флешка вставлена, но `status` пишет «not present / not verified»** —
  проверьте `lsblk -f` (метка `USBKEY`, UUID совпадает с `/etc/usbkey/uuid`) и
  журнал `usbkey-udev.service`: проверка читает `/usbkey.key` и сравнивает
  SHA-256 с `/etc/usbkey/config`.
- **После обновления перестал приниматься пароль на экране блокировки** —
  выполните `sudo usbkey repair` или проверьте `usbkey-pam-watch.path`.
- **Загрузка без флешки ждёт 20 секунд** — ожидаемое поведение `usbkey-wait`
  (или `keyfile-timeout=20s`/`rd.luks.key.tout` в sd-encrypt/dracut); затем
  появляется обычный запрос пароля диска.
- **Не поддерживаемый initramfs/загрузчик** — `sudo usbkey enroll` сообщит, что
  не найден `encrypt`/`sd-encrypt`/dracut. Проверьте `/etc/mkinitcpio.conf` и
  `HOOKS=` в `/etc/mkinitcpio.conf.d/*.conf`.
- **Нужно удалить всё** — `sudo usbkey disable`.

## Разработка и тесты

```bash
./tests/run-tests.sh
```

Тесты офлайн, не требуют root и реальных устройств: проверяют PAM-гейт,
generic-адаптеры автологина (greetd/SDDM/GDM/LightDM), правки cmdline для
GRUB/kernel cmdline/Limine/systemd-boot, `usbkey-wait` для `cryptkey=` и
`rd.luks.key=`, логику `usbkey-verify`, состояние «нужен пароль», запись
`/usbkey.log`, `usbkey-pre`, systemd-юниты, а также статические проверки
Windows-профиля.

Windows-тесты (парсинг всех `.ps1`, логика конфига/состояния/журнала) можно
запустить отдельно в PowerShell 5.1 или PowerShell 7 на любой ОС:

```powershell
powershell -ExecutionPolicy Bypass -File .\tests\test-windows.ps1
```

Структура репозитория:

```text
.
├── install.sh                  # установка Linux-профиля (без изменения LUKS/PAM)
├── src/
│   ├── bin/usbkey              # основной CLI (Arch Linux)
│   ├── lib/
│   │   ├── usbkey-common.sh    # общие функции: PAM, автологин, cmdline, сессии
│   │   ├── usbkey-check        # PAM-проверка (POSIX sh)
│   │   ├── usbkey-verify       # проверка ключа по SHA-256 + журнал
│   │   ├── usbkey-udev         # обработчик udev-событий
│   │   ├── usbkey-lock         # блокировка графических сессий
│   │   ├── usbkey-guard        # boot guard
│   │   ├── usbkey-pre          # выключение автологина после извлечения
│   │   ├── usbkey-first-login  # снятие требования после входа по паролю
│   │   └── 90-usbkey.rules.in  # шаблон udev-правила
│   ├── initcpio/               # хук usbkey-wait и его install-скрипт
│   └── systemd/                # unit-файлы
├── windows/                    # отдельный профиль Windows 10/11
│   ├── README.md               # инструкция и ограничения Windows-профиля
│   ├── install.ps1             # установка файлов и задач планировщика
│   ├── uninstall.ps1
│   ├── usbkey.ps1              # CLI: enroll/status/repair/disable
│   ├── usbkey-watch.ps1        # SYSTEM-наблюдатель: журнал, извлечение
│   ├── usbkey-pre.ps1          # SYSTEM перед входом: запрет автологина
│   ├── usbkey-first-login.ps1  # SYSTEM при входе: снятие гейта после пароля
│   ├── usbkey-user-agent.ps1   # агент пользователя: блокировка без флешки
│   └── lib/usbkey-common.ps1   # общие функции Windows-профиля
├── tests/
│   ├── run-tests.sh            # Linux-тесты + статические проверки Windows
│   └── test-windows.ps1        # офлайн-тесты Windows-профиля
├── docs/DESIGN.md              # архитектура, модель угроз, аргументация
├── SECURITY.md
└── LICENSE
```

## Ограничения (Linux и общее)

- **Ожидание флешки при загрузке — 20 секунд**; это задержка при загрузке без
  ключа, а не аппаратный таймаут. В shell-режиме dracut используется
  `rd.luks.key.tout=3` (поведение таймаута зависит от версии dracut).
- **PAM-гейт** закрывает только перечисленные выше сервисы. Если на системе
  используется нестандартный экран входа/блокировки с другим PAM-сервисом, его
  нужно добавить в список вручную; TTY `/etc/pam.d/login` намеренно открыт.
- **Отпечаток пальца** в Omarchy проверяется через
  `/etc/pam.d/omarchy-lock-fingerprint`, если файл существует; без флешки
  отпечаток тоже не принимается.
- **Извлечение при выключенном компьютере** обнаруживается только если на
  момент следующей загрузки флешки нет (в Linux — в `usbkey-pre`, в Windows —
  в `usbkey-pre`/наблюдателе). Вынуть и вставить флешку обратно, пока
  компьютер выключен, невозможно отличить от непрерывного присутствия:
  аппаратного события без питания нет.
- **Windows:** требуются Windows 10/11 и Windows PowerShell 5.1; профиль
  проверялся офлайн, а не на живом Windows-стенде. BitLocker-разблокировка
  опциональна и зависит от редакции Windows; агентский запрет разблокировки без
  флешки имеет кратковременное окно до повторной блокировки.
- **Профили раздельны:** Arch-профиль не читает `%ProgramData%\usbkey`, а
  Windows-профиль не читает `/etc/usbkey`; ключи и метки времени между ОС не
  синхронизируются.

## Лицензия

[MIT](LICENSE) © usbkey contributors
