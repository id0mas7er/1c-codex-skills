---
name: deepseek-test-1c
description: Функциональное тестирование доработок 1С силами DeepSeek через MCP 1c-testpilot — DeepSeek Harness в headless-режиме сам управляет тест-клиентом 1С в фоне, Claude потом разбирает отчёт и проверяет находки по коду. Используй когда просят «протестировать дипсиком / DeepSeek», «отдать тесты DeepSeek», прогнать промт тестирования в базе силами DeepSeek без участия пользователя.
argument-hint: <промт_тестирования.md> [--model deepseek-flash|deepseek-v4-pro] [--effort off|low|high|max]
allowed-tools:
  - Bash
  - PowerShell
  - Read
  - Write
  - Edit
  - Monitor
---

# /deepseek-test-1c — тестирование 1С силами DeepSeek + 1c-testpilot

DeepSeek Harness (`dsh --profile headless`, аналог `codex exec`) получает промт тестирования, сам запускает
тест-клиент 1С через MCP-сервер `1c-testpilot`, проходит сценарии и пишет отчёт. Claude запускает прогон,
ждёт завершения, разбирает отчёт, **проверяет каждую находку по коду** и исправляет дефекты.
Схема та же, что у `codex-test-1c`; отличается только исполнитель.

Ниже `<SKILL_DIR>` — каталог этого скилла (там лежат `scripts/` и `docs/`).

## Как устроено
- Исполнитель — десктоп-приложение **DeepSeek Harness** (`%LOCALAPPDATA%\Programs\DeepSeek Harness`),
  CLI — `resources\runtime\cli\bin\dsh.cmd`. Авторизация — **DeepSeek-аккаунт** пользователя
  (вход выполнен в приложении, токен в `~/.dsh/.credentials.yaml`). API-ключ `DEEPSEEK_API_KEY` **не нужен**.
- Раннер пишет в `WorkDir` патч-оверлей `testpilot.patch.yml` и запускает `dsh --profile headless --patch ...`.
  Профили пользователя в `~/.dsh/profiles` **не меняются**. Патч:
  - включает `authorization`, `deepseek-account`, `credentials` (в headless они выключены, без `authorization` —
    `ACCOUNT_SIGN_IN_REQUIRED`);
  - `agent-default-model` → `provider: deepseek-account`, модель и уровень рассуждений из параметров;
  - вставляет `@deepseek-ai/dsh-mcp-client` с `serverName: 1c-testpilot` (stdio, `toolCallTimeoutMs` 10 мин).
    Модель видит инструменты как `mcp__1c-testpilot__tc_*`.
- Где взять testpilot (по порядку): `-TestpilotExe`/`-TestpilotEnv` → переменные `TESTPILOT_EXE`/`TESTPILOT_ENV` →
  секция `[mcp_servers.1c-testpilot]` в `~/.codex/config.toml` (`command`, `--env-file` из `args`) →
  `%USERPROFILE%\.local\bin\1c-testpilot.exe`. Найденный путь раннер пишет в `status.txt` (`TESTPILOT …`).
- Рабочий каталог процесса = workspace агента: туда он вправе писать (отчёт); другие каталоги — `-AddDir`.

## Предусловия (проверить ДО запуска)
1. Пользователь загрузил в базу актуальную версию расширения/конфигурации. Не выяснено — спросить.
2. Нет «висящих» тест-клиентов: `Get-CimInstance Win32_Process -Filter "Name='1cv8.exe' or Name='1cv8c.exe'"`,
   ищем `/TESTCLIENT`. Процессы пользователя (Конфигуратор, его сеансы) НЕ убивать — только сообщить.
3. Промт самодостаточен: профиль testpilot (или база/пользователь/exe/version), сценарии с ожидаемым результатом,
   **путь файла отчёта**. Имена метаданных для `e1cib/list/...` проверить по code-index до прогона.
   Шаблон — `<SKILL_DIR>\docs\prompt-template.md`, рабочий пример — `<SKILL_DIR>\docs\example-smoke.md`.
4. Отчёт предыдущего прогона не перезаписывать: новый `WorkDir` или суффикс файла отчёта.
5. Пользователь вошёл в DeepSeek-аккаунт в приложении DeepSeek Harness. Признак проблемы — пробник
   падает с `ACCOUNT_SIGN_IN_REQUIRED` / `ACCOUNT_TOKEN_INVALID`: попросить пользователя войти в приложении.

## Порядок
1. **Рабочий каталог** — `<scratchpad>\deepseek-test-<слаг>` **полным путём** (короткий 8.3 вида `ABCD~1` раннер не примет).
   Не каталог с чужими `AGENTS.md`/инструкциями агента.
2. **Пробный запуск** (~10–20 с) — вход в аккаунт и связь с testpilot:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "<SKILL_DIR>\scripts\run-deepseek-test.ps1" -WorkDir "<WorkDir>\probe" -Probe
   ```
   В `<WorkDir>\probe\last_message.md` — ответ `list_profiles`, в `status.txt` — `TESTPILOT_CALLS` ≥ 1 и `EXIT 0`.
   Иначе до полного прогона не переходить: смотреть `stderr.log` и «Подводные камни».
3. **Полный прогон — отдельным процессом** (фоновая задача инструмента рвётся ~через 10 мин):
   ```powershell
   $p = Start-Process powershell.exe -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',
     '"<SKILL_DIR>\scripts\run-deepseek-test.ps1"','-PromptFile','"<промт.md>"','-WorkDir','"<WorkDir>"' `
     -WindowStyle Hidden -PassThru; "PID $($p.Id)"
   ```
   Опции: `-AddDir <каталог>` (повторяемо через запятую) — куда ещё можно писать отчёт; `-Model` (`deepseek-flash`
   по умолчанию, `deepseek-v4-pro`); `-Effort` (`max` по умолчанию). Преамбула `scripts/preamble.md`
   дописывается к промту автоматически; итоговый промт — `<WorkDir>\prompt.full.md`.
4. **Ожидание — Monitor**, `timeout_ms` 1800000; ждать `EXIT` в `<WorkDir>\status.txt` или исчезновения PID.
   Ход прогона — число строк `"type":"tool_call"` с `mcp__1c-testpilot__` в `events.jsonl` (UTF-8). Пример цикла:
   ```bash
   while true; do grep -q EXIT "$S" && { cat "$S"; break; }
     tasklist //FI "PID eq $PID" | grep -q $PID || { sleep 3; grep EXIT "$S" || echo "GONE without EXIT"; break; }
     n=$((n+1)); [ $((n%4)) -eq 0 ] && echo "calls: $(grep -c 'mcp__1c-testpilot__' "$W/events.jsonl")"
     sleep 30; done
   ```
   `EXIT 0` + `TESTPILOT_CALLS 0` (или прогон за минуту) = до 1С не дошёл — читать `last_message.md` и `stderr.log`.
5. **Разбор результата:**
   - прочитать `last_message.md` и файл отчёта; **сверить отчёт с `events.jsonl`** (вызовы `tool_call` / `tool_result`,
     размышления `thinking`): DeepSeek не видит скриншотов и может дописать то, чего не было;
   - каждую ⛔ проверить по коду и метаданным, найти причину; модель может принять поведение платформы за дефект;
   - ⚠️ из-за данных или окружения не выдавать за дефекты кода;
   - подтверждённые дефекты — исправить по правилам проекта, затем при необходимости повторить затронутые сценарии;
   - статус честно: «исправлено в коде, в базе не проверено» ≠ «проверено».
6. **Итог — в память проекта** — по тем же правилам, что в `codex-test-1c` (п. 6): тематический файл, дописать,
   дата, версия, база, путь к отчёту и промту, ✅/⛔/не проверено, тестовые данные, новые грабли. Без сырых логов и секретов.

## Подводные камни (DeepSeek Harness 44.7, ноябрь 2026)
- **Скриншотов модель не видит** — только текст. На формах со сложной вёрсткой ей труднее, чем Codex;
  в промте давать точные имена команд и заголовки колонок.
- **`tc_form` требует ref управляемой формы**, а не окна (`unsupported_receiver: Pass a ManagedForm ref.`):
  ref формы — из `tc_app get_child_objects` по ref окна. Преамбула это говорит.
- **`get_command_interface`**: сначала `all_sections=true` без фильтров, только потом `section`/`search`
  (иначе `invalid_argument` / `command_catalogue_unavailable`).
- **Заставка после `launch_client`**: `get_active_window` возвращает `ok: false` или `timed out` ~1 мин — это норма.
- **Окно «Монитор Портала 1С:ИТС»** может открыться при старте — модель закрывает его сама.
- **Неверная `e1cib/list/...`** даёт модальное окно «Неверно задана навигационная ссылка», а не `ok: false`.
  Имена метаданных брать из выгрузки, не по памяти: в ERP/УХ поступление — `Документ.ПоступлениеТоваровУслуг`,
  не `ПриобретениеТоваровУслуг`.
- **Кодировки:** раннер подаёт промт через файл (UTF-8) и пишет `events.jsonl`/`stderr.log` в UTF-8.
  Если запускать `dsh` вручную из PowerShell 5.1 с `2>` — stderr станет UTF-16, а промт через конвейер без
  `$OutputEncoding = UTF8` превратится в `?????`.
- **`Set-Location` в PowerShell-туле Claude сдвигает рабочую папку сессии** — `dsh` запускать только раннером
  (`Start-Process -WorkingDirectory`).
- **`--approval-policy never`** обязателен: в headless без него `ask`, а спросить некого.
- Где смотреть, что видела модель: `<WorkDir>\events.jsonl`; сессии dsh — `~/.dsh/sessions`.

## Файлы
- `scripts/run-deepseek-test.ps1` — раннер (`-PromptFile`, `-WorkDir`, `-AddDir`, `-Model`, `-Effort`,
  `-TestpilotExe`, `-TestpilotEnv`, `-Probe`). Только ASCII.
- `scripts/preamble.md` — общая преамбула для любого промта тестирования 1С.
- `docs/prompt-template.md` — шаблон промта; `docs/example-smoke.md` — проверенный smoke-промт (запуск клиента по
  профилю, список документов, чтение строк, остановка).
