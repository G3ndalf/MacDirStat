# MacDirStat 2.0

**Версия в разработке · macOS 14+ · только Apple Silicon (arm64)**
[English overview](#english) · [Стабильные версии](https://github.com/G3ndalf/MacDirStat/releases) · [Проверки и тестовые сборки](https://github.com/G3ndalf/MacDirStat/actions/workflows/macos.yml)

## Что попробовать

1. Открой диск или папку, дождись появления карты и нажми ⌘F. Например, выбери видео больше 1 ГБ, изменённые более полугода назад. Открой результат на карте или просмотри его пробелом.
2. Обнови карту сочетанием ⌘R. В «Истории» нажми «Сравнить» и выбери две даты с одинаковой настройкой облака. Открой выросшую папку, чтобы найти источник изменений.
3. В «Дубликатах» задай локальную папку и порог размера. MacDirStat сравнивает содержимое файлов на этом Mac. Отметь копию, которую нужно сохранить, затем проверь пути остальных.
4. В «Очистке» проверь кеши, логи и старые загрузки. В «Разработке» выбери место хранения проектов. Удаление запрашивает подтверждение. Программа не очищает Корзину.
5. Нажми ⌘, и выбери язык, оформление, режим сканирования облачных папок и параметры мониторинга. Подключение к GitHub для проверки версий включается отдельно.

## Ограничения

- Размер карты отражает выделенные блоки. Изменение свободного места может отличаться из-за общей памяти клонов APFS, снимков системы и Корзины. Данные в Корзине продолжают занимать место.
- Карты 1.4–1.5 доступны для просмотра. Для проверки личности файла и фильтра по дате обнови старую карту. Резервную копию пользовательских документов нужно хранить отдельно.
- Прямое удаление системных путей, облачных объектов и защищённых пакетов заблокировано. Подтверждение macOS может занять время. Остановка прерывает оставшуюся очередь после завершения текущего запроса.
- Место, занятое Docker, симуляторами и возможными остатками приложений, показано для ручной проверки. Пользуйся средствами управления соответствующей программы. Данные внутри общих контейнеров могут принадлежать нескольким приложениям.

## English

MacDirStat 2.0.1 requires a Mac with Apple silicon and macOS 14 or newer. Choose a volume or drag a folder into the window. Press ⌘F to search a saved scan by name, extension, size, type or modification date. Use Space to preview a local file, ⇧⌘F to reveal it in Finder and ⌘R to rescan. In History, compare two completed scans of the same location with matching cloud settings. Up to five completed versions are kept locally.

The disk scanner reads file metadata. Duplicate detection reads local files in chunks, groups them by size and SHA-256, and compares their bytes before offering a choice. Keep at least one original. Changes in file identity or folder contents can stop a move. Review the paths and back up important documents. MacDirStat never empties Trash. System files, cloud locations and ambiguous application data are protected. Docker, simulators and potential application leftovers are for review only.

Settings offers English and Russian, system/light/dark appearance, an optional menu bar monitor and low space alerts. Daily comparisons require two samples roughly 24 hours apart. Measurements run while the app is running. No account or telemetry. Update checks and automatic DMG downloads are opt-in. The app verifies the release asset size and SHA-256 and leaves installation to you.

Read [First Launch](FirstLaunch.txt) before opening a test build. There is no Developer ID signature or Apple notarization. Stable builds are available on [GitHub Releases](https://github.com/G3ndalf/MacDirStat/releases).

## Проверка перед релизом

- Запусти ./check.sh на Mac с Xcode 26 или новее. Тесты работают на временных файлах.
- Собери образ через ./scripts/build-dmg.sh. Проверь, что у программы только одна архитектура arm64. Сверь контрольную сумму и подпись копии приложения после переноса с образа. Эти шаги есть и в GitHub Actions.
- На тестовом Mac проверь первый запуск из «Программ», отказ от полного доступа, смену языка, обе темы и клавиатурную навигацию. Проверь всплывающие панели в минимальном размере окна.
- На тестовых данных проверь остановку облачного прохода, закрытие и повторный запуск, сравнение версий, неизменность сохранённой копии и отказ системы при переносе. При проверке приложений используй специально созданный пакет без личных документов.
- Для большого скана запиши объём памяти и время до появления локальной карты отдельно от времени обхода облака. Повтори после выхода на главный экран.
