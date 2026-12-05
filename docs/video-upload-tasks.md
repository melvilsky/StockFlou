# Видео для стоков — задачи

Запуск через Grok, у всех задач fast-режим: `-m "<model>[fast=true]"`; уровень reasoning (effort) указан у каждой задачи.
Шаблон (из корня worktree):

```sh
grok -p "$(cat <<'EOF'
Прочитай AGENTS.md и docs/video-upload-tasks.md, выполни задачу <ID>. Не трогай другие задачи. В конце запусти flutter analyze и тесты.
EOF
)" -m "grok-4.7[fast=true]" --effort <effort> --permission-mode acceptEdits
```

Почему такие уровни: `high` — конкурентность, сеть и протоколы, где ошибка = порча файла или зависание; `medium` — логика с ветвлениями и форматами; `low` — механическая UI-обвязка.

---

## Этап 1 — рабочий минимум

### T1. SFTP: крупные чанки и конвейерная запись — effort `high`
`lib/core/services/upload/sftp_upload_gateway.dart`
- Убрать последовательный `await remoteFile.writeBytes` по 16 КБ на пакет: писать большими блоками (например, 256 КБ – 1 МБ) и держать несколько запросов в полёте (pipelining), совместимо с AWS Transfer (Adobe Stock).
- Готово, когда: 1 ГБ уходит без ~65 тыс. последовательных RTT; есть тест на корректную сборку файла по смещениям.

### T2. SFTP: truncate и защита от пустого файла — effort `medium`
- Добавить `SftpFileOpenMode.truncate` в `sftp.open`, чтобы при ретрае не оставался «хвост» старого файла.
- `fileSize == 0` → понятная ошибка до открытия соединения.

### T3. SFTP: троттлинг прогресса — effort `medium`
- `UploadProgressEvent` отдавать раз в 1–2 % или по таймеру (как в FTPS), а не на каждые 64 КБ.

### T4. Очередь: редкая запись прогресса в БД — effort `medium`
`lib/core/state/upload_queue_provider.dart`
- Не делать UPDATE в SQLite на каждое событие прогресса: писать по шагу (например, 5 %) или на смене статуса; UI-состояние можно обновлять чаще.
- Зависит от: T3 (лучше делать вместе).

### T5. FTPS: keepalive control-соединения и таймаут финализации — effort `high`
`lib/core/services/upload/ftps_upload_gateway.dart`
- Включить TCP keepalive на control-сокете, чтобы NAT/фаервол не закрыл его за 10–30 мин передачи.
- Таймаут ожидания `226` после передачи данных сделать зависимым от размера файла, а не фиксированные 45 с в `_nextLine()`.

### T6. Очередь: лимит параллельности для видео — effort `high`
- Сейчас `maxConcurrentJobs = 3` (`upload_queue_provider.dart:222`) для всех файлов. Нужно не больше 1 видео одновременно (фото — прежний лимит).
- Тест на планировщик: 2 видео + 3 фото → одновременно 1 видео и до 2 фото.

### T7. UI: пауза и ретрай начинают с 0 % — effort `low`
- Явно показывать в строке очереди, что после паузы/ретрая видео загрузится заново (докачка — отдельная задача T19).

### T8. Профильный CSV: Adobe Stock — effort `medium`
`lib/core/services/csv_metadata_service.dart`
- Колонки `Filename,Title,Keywords,Category,Releases`; UTF-8, RFC 4180.
- Лимиты: ≤ 5000 строк и ≤ 1 МБ на файл (иначе делить на части), Filename ≤ 30, Title ≤ 70, Keywords 5–50 → строки, которые нарушают лимиты, возвращать списком ошибок, а не молча обрезать.
- Сейчас Category пустая (до T16). Тесты на экранирование, лимиты и разбиение на части.

### T9. Профильный CSV: Shutterstock — effort `medium`
- Колонки `Filename,Description,Keywords,Categories,Illustration,Mature Content,Editorial`.
- Description 5–200, Keywords 7–50, `Illustration = no`, Editorial = `yes/no` (из `IsEditorial`).
- Подсказка в UI: CSV грузится в портале после того, как видео появятся в «Not Yet Submitted» (по FTPS уходят только видео).
- Зависит от: T8 (общий каркас экспорта).

### T10. Кнопка «Экспорт CSV для стока» в редакторе — effort `low`
`lib/features/generation/presentation/widgets/generation_editor_panel.dart`
- Выбор стока (Adobe / Shutterstock) → диалог сохранения файла → отчёт о пропущенных строках.
- Зависит от: T8, T9.

### T11. Экспорт CSV со вкладки «Загрузки» — effort `low`
`lib/features/history/presentation/history_screen.dart`
- Экспорт по уже загруженной партии видео выбранного стока.
- Зависит от: T8, T9.

---

## Этап 2 — защита от реджектов

### T12. Блокер по контейнеру для стока — effort `medium`
`lib/core/services/qc_checker.dart`, `lib/core/constants/app_constants.dart`
- QcChecker начинает учитывать `stockKey` и тип файла (видео/фото).
- Adobe: `.mov .mp4 .mpg`; Shutterstock: `.mov .mp4`. `.avi .mkv .m4v` в очередь не попадают (blocker).

### T13. Чтение техпараметров видео через exiftool — effort `medium`
`lib/core/services/metadata_service.dart` (рядом с `hasAudio`)
- Размер, длительность, разрешение, FPS, кодек, наличие аудио → одна модель `VideoTechInfo`. Тест на разбор вывода exiftool по фикстуре JSON.

### T14. Видео-QC по техпараметрам — effort `medium`
- Blocker: размер (Adobe ≤ 3,9 ГБ, Shutterstock ≤ 10 ГБ), длительность 5–60 с.
- Warning: нестандартные разрешение / FPS / кодек, аудиодорожка.
- Зависит от: T12, T13.

### T15. Лимиты метаданных по стоку в QC — effort `low`
- Shutterstock: ≥ 7 ключевых слов (сейчас `minKeywords = 5`), Description 5–200.
- Adobe: Filename ≤ 30, Title ≤ 70.
- Лимиты взять из тех же констант, что и CSV (T8/T9), чтобы не расходились.

---

## Этап 3 — удобство

### T16. Категории стоков в AppFile и БД — effort `medium`
`lib/models/app_file.dart` + миграция БД + поле в редакторе
- Отдельно Adobe Category (число) и Shutterstock Categories (до 2 из списка). Заполняют колонки CSV в T8/T9.

### T17. Размер и скорость в строке очереди — effort `low`
- «340 / 1200 МБ · 8,4 МБ/с» и оценка оставшегося времени.
- Зависит от: T3/T4.

### T18. Запись QuickTime/XMP в .mov/.mp4 (по требованию) — effort `medium`
`metadata_service.dart`
- Отдельная ветка `-XMP-dc:*`, `-QuickTime:*` без JPEG/IPTC-флагов; только ручной запуск (ExifTool переписывает весь файл), не перед загрузкой.

### T19. (Опционально) Докачка после обрыва — effort `high`
- SFTP: дописывать с offset размера удалённого файла; FTPS: `REST`, если сервер поддерживает. Если нет — оставить вариант T7.

---

## Порядок и параллельность
- Можно делать параллельно: {T1, T2, T3+T4}, T5, T6, T7, T8→T9→{T10, T11}.
- Этап 2: T12 и T13 параллельно → T14; T15 после T8/T9.
- Этап 3: в любом порядке после этапа 1.
