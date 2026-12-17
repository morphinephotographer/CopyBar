import Foundation

enum S {
    static var files: String { tr("files", "файлов", "файлів") }
    static var smart: String { tr("Smart Actions", "Умные действия", "Розумні дії") }
    static var tasks: String { tr("Tasks", "Задачи", "Завдання") }
    static var start: String { tr("Start", "Запустить", "Почати") }
    static var cancel: String { tr("Cancel", "Отмена", "Скасувати") }
    static var retry: String { tr("Retry", "Повторить", "Повторити") }
    static var close: String { tr("Close", "Закрыть", "Закрити") }
    static var save: String { tr("Save", "Сохранить", "Зберегти") }
    static var copy: String { tr("Copy text", "Копировать текст", "Копіювати текст") }
    static var settings: String { tr("Settings", "Настройки", "Налаштування") }
    static var models: String { tr("Models & engines", "Модели и движки", "Моделі та рушії") }
    static var original: String { tr("Original", "Исходный", "Початковий") }
    static var language: String { tr("Language", "Язык", "Мова") }
    static var automatic: String { tr("Automatic", "Автоматически", "Автоматично") }
    static var unavailable: String { tr("The source is unavailable or unsupported.", "Исходник недоступен или не поддерживается.", "Джерело недоступне або не підтримується.") }
    static var invalid: String { tr("Invalid file, URL or processing settings.", "Некорректный файл, ссылка или настройки обработки.", "Некоректний файл, посилання або налаштування обробки.") }
    static var noSpace: String { tr("Not enough free disk space.", "Недостаточно места на диске.", "Недостатньо місця на диску.") }
    static var unsafeArchive: String { tr("Unsafe archive: paths, links, size or expansion limits failed validation.", "Небезопасный архив: пути, ссылки, размер или объём распаковки не прошли проверку.", "Небезпечний архів: шляхи, посилання, розмір або обсяг розпакування не пройшли перевірку.") }
    static var verification: String { tr("Integrity verification failed.", "Проверка целостности не пройдена.", "Перевірку цілісності не пройдено.") }
    static var missingEngine: String { tr("Install the required engine in Models & engines.", "Установите нужный движок в разделе «Модели и движки».", "Установіть потрібний рушій у розділі «Моделі та рушії».") }
    static var missingModel: String { tr("Download a Whisper model in Models & engines first.", "Сначала загрузите модель Whisper в разделе «Модели и движки».", "Спочатку завантажте модель Whisper у розділі «Моделі та рушії».") }
    static var noSpeech:String { tr("No speech was recognized in this recording.","В этой записи не удалось распознать речь.","У цьому записі не вдалося розпізнати мовлення.") }
    static var processFailed: String { tr("The processing engine failed. Check the source and selected format.", "Ошибка движка обработки. Проверьте исходник и выбранный формат.", "Помилка рушія обробки. Перевірте джерело та вибраний формат.") }
    static var targetFailed: String { tr("The requested file size could not be reached. Choose a larger limit or lower resolution.", "Не удалось уложиться в заданный размер. Увеличьте лимит или уменьшите разрешение.", "Не вдалося вкластися в заданий розмір. Збільште ліміт або зменште роздільність.") }
    static var interrupted: String { tr("Interrupted. Retry to continue from the last saved stage.", "Прервано. Повторите для продолжения с сохранённого этапа.", "Перервано. Повторіть для продовження зі збереженого етапу.") }
    static func action(_ a: SmartAction) -> String {
        switch a {
        case .download: return tr("Download", "Скачать", "Завантажити")
        case .video: return tr("Video", "Видео", "Відео")
        case .audio: return tr("Audio", "Аудио", "Аудіо")
        case .transcribe: return tr("Transcribe", "Распознать речь", "Розпізнати мовлення")
        case .smallVideo: return tr("Download & compress", "Скачать и сжать", "Завантажити та стиснути")
        case .lecture: return tr("Lecture · audio + TXT + SRT", "Лекция · аудио + TXT + SRT", "Лекція · аудіо + TXT + SRT")
        case .podcast: return tr("Podcast · MP3 + text", "Подкаст · MP3 + текст", "Подкаст · MP3 + текст")
        case .subtitles: return tr("Download subtitles", "Скачать субтитры", "Завантажити субтитри")
        case .open: return tr("Open", "Открыть", "Відкрити")
        case .copyLink: return tr("Copy link", "Копировать ссылку", "Копіювати посилання")
        case .compress: return tr("Compress", "Сжать", "Стиснути")
        case .convert: return tr("Convert", "Конвертировать", "Конвертувати")
        case .extractAudio: return tr("Extract audio", "Извлечь аудио", "Витягти аудіо")
        case .frames: return tr("Extract frames", "Извлечь кадры", "Витягти кадри")
        case .info: return tr("Information", "Информация", "Інформація")
        case .resize: return tr("Resize", "Изменить размер", "Змінити розмір")
        case .instagram: return tr("Instagram · Post", "Instagram · Post", "Instagram · Post")
        case .extractText: return tr("Extract text", "Извлечь текст", "Витягти текст")
        case .extractImages: return tr("Extract images", "Извлечь изображения", "Витягти зображення")
        case .createArchive: return tr("Create archive", "Создать архив", "Створити архів")
        case .extract: return tr("Extract archive", "Распаковать", "Розпакувати")
        }
    }
}
enum ToolkitError: String, Codable, LocalizedError, Sendable {
    case invalid, unavailable, noSpace, unsafeArchive, verification, missingEngine, missingModel, processFailed, targetFailed, tooLarge,noSpeech
    typealias Code=ToolkitError
    var code:Self { self }
    init(_ code:Self) { self=code }
    var errorDescription: String? {
        switch self {
        case .invalid: return S.invalid; case .unavailable: return S.unavailable; case .noSpace: return S.noSpace
        case .unsafeArchive: return S.unsafeArchive; case .verification: return S.verification
        case .missingEngine: return S.missingEngine; case .missingModel: return S.missingModel;case .noSpeech:return S.noSpeech
        case .processFailed: return S.processFailed; case .targetFailed: return S.targetFailed; case .tooLarge:return S.invalid
        }
    }
}
