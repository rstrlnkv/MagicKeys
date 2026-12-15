// MagicKeys — настройка Apple Magic Keyboard для Windows.
// Copyright (C) 2026 r.strlnkv
// Свободная программа под GNU General Public License v3 или новее; см. LICENSE.

using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Xml.Serialization;
using Microsoft.Win32;

namespace MagicKeys
{
    /// <summary>Модификаторы, которые умеет различать хук. Порядок важен только для списков в интерфейсе.</summary>
    public enum ModKey
    {
        None,       // клавиша выключается совсем
        LCtrl,
        RCtrl,
        LWin,
        RWin,
        LAlt,
        RAlt,
        LShift,
        RShift,
        CapsLock,
        Escape
    }

    /// <summary>Откуда берётся третий уровень раскладки.</summary>
    public enum OptLevel
    {
        Off,            // не трогать: ⌥ остаётся обычным Alt
        RightOption,    // правый ⌥ — как AltGr; левый по-прежнему открывает меню
        AnyOption       // любой ⌥, как в macOS; меню по Alt перестанут открываться
    }

    /// <summary>Связка «язык ввода Windows → раскладка Apple».</summary>
    public sealed class LayoutBinding
    {
        public string Lang;    // LANGID четырьмя шестнадцатеричными цифрами, например 0419
        public string Layout;  // идентификатор файла раскладки, например ru
    }

    public sealed class Settings
    {
        public bool Enabled = true;

        /// <summary>Приостанавливать переназначения, пока Magic Keyboard не подключена.</summary>
        public bool PauseWhenAppleAbsent = true;

        /// <summary>true — F1…F12 сразу дают медиафункции (как в macOS); false — остаются F-клавишами.</summary>
        public bool MediaFirst = true;

        /// <summary>Клавиша-заменитель Fn: с ней режим F-клавиш временно переворачивается.</summary>
        public ModKey FnSubstitute = ModKey.RAlt;

        /// <summary>Действия для F1…F24 — идентификаторы из <see cref="Actions"/>.</summary>
        public string[] FKeys = DefaultFKeys();

        /// <summary>
        /// Для какого поколения подобран набор в FKeys. Нужно, чтобы подставить
        /// заводские назначения самой — но только пока человек их не трогал.
        /// </summary>
        public AppleGen FKeysGen = AppleGen.Unknown;

        public const string ChannelStable = "stable";
        public const string ChannelDev = "dev";

        /// <summary>Какие выпуски предлагать: только готовые или ранние тоже.</summary>
        public string UpdateChannel = ChannelStable;
        public bool AutoCheck;
        public bool AutoDownload;

        /// <summary>Когда в последний раз спрашивали GitHub. Пусто — ни разу.</summary>
        public string UpdateChecked = "";

        /// <summary>Клавиша ⌧ на цифровом блоке: у Apple это «clear», Windows видит Num Lock.</summary>
        public string NumpadClear = "key.delete";

        /// <summary>Клавиша ⏏ — приходит не как клавиша, а отчётом медиастраницы.</summary>
        public string EjectKey = "none";

        /// <summary>Во что превращается каждая клавиша-модификатор.</summary>
        public ModKey MapLCtrl = ModKey.LCtrl;

        /// <summary>
        /// Правый control — он есть у всех полноразмерных клавиатур Apple.
        ///
        /// Заведён позже прочих: в программе было записано, что такой клавиши у Apple
        /// не бывает, и обмер официальных снимков это опроверг — она стоит в нижнем
        /// ряду справа у A1243, A1843, A2520 и A3119. До того готовая схема «⌘ работает
        /// как Ctrl» уводила левый control и оставляла правый контролом, а поправить
        /// это было негде. С завода — сам собой: у тех, кто его не трогал, не меняется
        /// ничего.
        /// </summary>
        public ModKey MapRCtrl = ModKey.RCtrl;
        public ModKey MapLWin = ModKey.LWin;
        public ModKey MapLAlt = ModKey.LAlt;
        public ModKey MapRAlt = ModKey.RAlt;
        public ModKey MapRWin = ModKey.RWin;
        public ModKey MapCapsLock = ModKey.CapsLock;

        /// <summary>Исполнение клавиатуры. «Auto» — определять по нажатиям.</summary>
        public PhysLayout Physical = PhysLayout.Auto;

        /// <summary>Воспроизводить раскладки macOS: то, что напечатано на клавишах Apple.</summary>
        public bool AppleLayoutEnabled = false;

        /// <summary>
        /// Каким ⌥ набирается третий уровень (символы, напечатанные на клавише третьими).
        ///
        /// По умолчанию — никаким. Правый ⌥ с завода занят заменой Fn, и одна клавиша
        /// не может делать оба дела сразу: карточка «Правый ⌥» спрашивает именно об этом,
        /// одним вопросом. Прежнее умолчание отвечало на него дважды и по-разному —
        /// карточка показывала «Клавиша Fn», а третий уровень при этом был включён.
        /// Вдобавок он всё равно ничего не набирал: раскладки Apple с завода выключены.
        /// </summary>
        public OptLevel OptLevel = OptLevel.Off;

        /// <summary>Какая раскладка Apple применяется к какому языку ввода Windows.</summary>
        public LayoutBinding[] LayoutBindings = new LayoutBinding[0];

        /// <summary>Навигация как в macOS: Fn+стрелки, Fn+Backspace, Fn+Enter.</summary>
        public bool FnNavigation = true;

        /// <summary>⌘+Tab переключает окна так же, как Alt+Tab.</summary>
        // Включено: это первое, что человек с мака жмёт не глядя, а выключенным оно
        // давало молчание. Техническая причина держать его выключенным отпала, когда
        // перед отпусканием Win стали подсовывать незанятый код — иначе выскакивал «Пуск».
        public bool CmdTabSwitchesWindows = true;

        /// <summary>Переводить сочетания macOS в виндовые: ⌘C, ⌘←, ⌘Q и прочие.</summary>
        // Включены сразу: ради них программа и переделывалась. Выключенными по умолчанию
        // они означали, что пришедший с мака при первом запуске не получает ничего.
        public bool MacShortcuts = true;

        /// <summary>Какие сочетания выключены по отдельности — список их ключей.</summary>
        public string[] MacShortcutsOff = new string[0];

        public const string SpaceCmd = "cmd";
        public const string SpaceCtrl = "ctrl";
        public const string SpaceNone = "none";

        /// <summary>
        /// На какой клавише с пробелом живёт поиск. Второй достаётся переключение языка —
        /// так это устроено на маке, и так написано в карточке.
        ///
        /// Одно поле, а не два. Двумя выражались девять состояний на вопрос с тремя
        /// ответами: шесть из них из окна недостижимы, а что делать при «поиск на обеих»,
        /// не было решено нигде. Хуже того, умолчание не совпадало ни с одним пунктом
        /// списка — до первого касания ⌃Space не делал ничего, а после касания, даже
        /// если выбрали то же самое, начинал переключать язык.
        /// </summary>
        public string SpaceSearch = SpaceCmd;

        /// <summary>Роль ⌘+пробела: search, language или none.</summary>
        public string CmdSpace
        {
            get { return SpaceSearch == SpaceCmd ? "search" : (SpaceSearch == SpaceCtrl ? "language" : "none"); }
        }

        /// <summary>Роль ⌃+пробела — зеркало предыдущей.</summary>
        public string CtrlSpace
        {
            get { return SpaceSearch == SpaceCtrl ? "search" : (SpaceSearch == SpaceCmd ? "language" : "none"); }
        }

        /// <summary>
        /// Режим разработчика: показывает то, что обычному человеку только мешает, —
        /// страницу «Диагностика», коды языков ввода у списка раскладок и имя значения
        /// в реестре на странице драйвера. Журнал сюда не относится — он включается ключом --log.
        /// </summary>
        public bool DeveloperMode = false;

        /// <summary>Включено ли конкретное сочетание.</summary>
        public bool MacEnabled(string id)
        {
            if (MacShortcutsOff == null) return true;
            for (int i = 0; i < MacShortcutsOff.Length; i++)
                if (MacShortcutsOff[i] == id) return false;
            return true;
        }

        public void MacSet(string id, bool on)
        {
            var list = new System.Collections.Generic.List<string>();
            if (MacShortcutsOff != null) list.AddRange(MacShortcutsOff);
            list.Remove(id);
            if (!on) list.Add(id);
            MacShortcutsOff = list.ToArray();
        }

        /// <summary>Запускаться сразу свёрнутой в значок, без окна.</summary>
        public bool StartMinimized = false;

        /// <summary>
        /// Шаг яркости. Постоянная, а не настройка: три значения одного вкуса, и кому
        /// десять процентов много — нажмёт один раз вместо двух.
        /// </summary>
        public const int BrightnessStep = 10;

        /// <summary>F1…F24 — больше в Windows не бывает.</summary>
        public const int MaxFKeys = 24;

        public static string[] DefaultFKeys()
        {
            return new string[]
            {
                "brightness.down",  // F1
                "brightness.up",    // F2
                "sys.taskview",     // F3  — Mission Control
                "sys.search",       // F4  — Launchpad / Spotlight
                "none",             // F5  — подсветки клавиш у Magic Keyboard нет
                "none",             // F6
                "media.prev",       // F7
                "media.play",       // F8
                "media.next",       // F9
                "volume.mute",      // F10
                "volume.down",      // F11
                "volume.up",        // F12
                // F13–F24: на клавишах Apple ничего не напечатано, поэтому по умолчанию
                // они остаются собой.
                "none", "none", "none", "none", "none", "none",
                "none", "none", "none", "none", "none", "none"
            };
        }

        public string FKey(int index)
        {
            if (FKeys == null || index < 0 || index >= FKeys.Length) return "none";
            return FKeys[index] ?? "none";
        }

        /// <summary>
        /// Какая раскладка Apple отвечает за этот язык ввода Windows.
        ///
        /// Сначала то, что человек выбрал руками. Если не выбирал — подбираем сами
        /// по коду языка: файлы названы теми же кодами, что и культуры Windows
        /// (ru.xml, de.xml, en-GB.xml), и совпадение здесь не догадка, а тождество.
        /// Прежде это была таблица из тридцати с лишним строк, которую человек сводил
        /// вручную, — и, включив раскладки Apple, он не получал ничего и не понимал
        /// почему: по умолчанию не было привязано ни одного языка.
        /// </summary>
        public string LayoutFor(int langId)
        {
            string hex = langId.ToString("X4");
            if (LayoutBindings != null)
                foreach (LayoutBinding b in LayoutBindings)
                    if (b != null && String.Equals(b.Lang, hex, StringComparison.OrdinalIgnoreCase))
                        return String.IsNullOrEmpty(b.Layout) ? null : b.Layout;
            return GuessLayout(langId);
        }

        /// <summary>Раскладка по коду языка: сперва точная («en-GB»), потом общая («en»).</summary>
        public static string GuessLayout(int langId)
        {
            try
            {
                CultureInfo c = CultureInfo.GetCultureInfo(langId & 0xFFFF);
                if (Layouts.ById(c.Name) != null) return c.Name;
                string two = c.TwoLetterISOLanguageName;
                if (Layouts.ById(two) != null) return two;
            }
            catch { /* язык, которого нет в списке культур, — просто не подбираем */ }
            return null;
        }

        /// <summary>Что человек выбрал для этого языка руками, или null, если не выбирал.</summary>
        public LayoutBinding BindingFor(int langId)
        {
            string hex = langId.ToString("X4");
            if (LayoutBindings != null)
                foreach (LayoutBinding b in LayoutBindings)
                    if (b != null && String.Equals(b.Lang, hex, StringComparison.OrdinalIgnoreCase))
                        return b;
            return null;
        }

        /// <summary>
        /// Выбор человека для языка. Пустая раскладка — это «не подменять», и это тоже
        /// выбор: его надо запомнить. Раньше пустая строка стирала привязку, а пустая
        /// привязка от «подобрать самой» неотличима — и «не подменять» нельзя было выбрать
        /// вовсе: подбор возвращался следующей же перерисовкой.
        /// </summary>
        public void SetLayoutFor(int langId, string layout)
        {
            string hex = langId.ToString("X4");
            var list = new List<LayoutBinding>();
            if (LayoutBindings != null)
                foreach (LayoutBinding b in LayoutBindings)
                    if (b != null && !String.Equals(b.Lang, hex, StringComparison.OrdinalIgnoreCase))
                        list.Add(b);
            LayoutBinding nb = new LayoutBinding();
            nb.Lang = hex; nb.Layout = layout == null ? "" : layout;
            list.Add(nb);
            LayoutBindings = list.ToArray();
        }

        /// <summary>Убрать выбор человека: раскладка снова подбирается по языку.</summary>
        public void ClearLayoutFor(int langId)
        {
            string hex = langId.ToString("X4");
            var list = new List<LayoutBinding>();
            if (LayoutBindings != null)
                foreach (LayoutBinding b in LayoutBindings)
                    if (b != null && !String.Equals(b.Lang, hex, StringComparison.OrdinalIgnoreCase))
                        list.Add(b);
            LayoutBindings = list.ToArray();
        }

        /// <summary>
        /// Снимок для тех, кто читает настройки с чужого потока.
        ///
        /// Живой объект настроек правит окно — прямо в полях, по одному на каждое
        /// движение галочки. А поток перехвата читает их из обработчика на каждое
        /// нажатие, без всякой синхронизации. Пока каждое поле умещается в машинное
        /// слово, это сходит с рук: чтение отдаёт либо старое значение, либо новое,
        /// и оба осмысленны. Но правило это нигде не записано, а держится оно на
        /// свойстве, которого никто не обещал. Первое же составное значение — список
        /// или пара полей, которые обязаны меняться вместе, — сломается молча и редко,
        /// то есть самым дорогим способом.
        ///
        /// Поэтому потокам, кроме оконного, достаётся не сам объект, а его копия,
        /// и меняется она только целиком: Engine.Apply кладёт новый снимок вместо
        /// старого. Внутри снимка ничего не правят — он существует, чтобы его читали.
        /// </summary>
        public Settings Snapshot()
        {
            Settings s = (Settings)MemberwiseClone();

            // Массивы копируем перебором полей, а не поимённо. Поимённый список — ловушка
            // ровно того рода, ради которой снимок и заводился: следующее добавленное поле
            // разделилось бы между окном и потоком перехвата молча, компилятор бы смолчал,
            // а разошлось бы редко и на живой машине.
            foreach (FieldInfo f in Fields())
            {
                var array = f.GetValue(this) as Array;
                if (array == null) continue;

                var copy = (Array)array.Clone();
                // Массив ссылок копируем вглубь: иначе поделили бы сами элементы.
                if (!f.FieldType.GetElementType().IsValueType && f.FieldType.GetElementType() != typeof(string))
                    for (int i = 0; i < copy.Length; i++)
                    {
                        var b = copy.GetValue(i) as LayoutBinding;
                        if (b != null) copy.SetValue(new LayoutBinding { Lang = b.Lang, Layout = b.Layout }, i);
                    }
                f.SetValue(s, copy);
            }
            return s;
        }

        private static FieldInfo[] _fields;

        /// <summary>
        /// Поля настроек — один раз и навсегда. Заодно проверка: ссылочное поле, которое
        /// не строка, не массив и не перечисление, снимок не умеет копировать, и о таком
        /// надо узнать сразу, а не через месяц по странному поведению.
        /// </summary>
        private static FieldInfo[] Fields()
        {
            if (_fields != null) return _fields;
            FieldInfo[] all = typeof(Settings).GetFields(BindingFlags.Public | BindingFlags.Instance);
            foreach (FieldInfo f in all)
            {
                Type t = f.FieldType;
                if (t.IsValueType || t == typeof(string)) continue;
                if (t.IsArray)
                {
                    // Массив копируется вглубь только там, где известен вид элемента.
                    // Массив каких-нибудь других объектов Clone() скопирует по ссылкам,
                    // и окно с перехватом снова поделят одни и те же элементы — молча.
                    Type e = t.GetElementType();
                    if (e.IsValueType || e == typeof(string) || e == typeof(LayoutBinding)) continue;
                    Diag.Log("снимок настроек копирует массив " + f.Name + " только по ссылкам: " +
                             "вид элемента " + e.Name + " ему неизвестен, допишите его в Snapshot");
                    continue;
                }
                Diag.Log("снимок настроек не умеет копировать поле " + f.Name + " типа " + t.Name +
                         " — оно будет общим с окном");
            }
            _fields = all;
            return all;
        }

        // ---------- обновления ----------
        //
        // Когда проверяли — обычное поле настроек; здесь только перевод в дату и обратно.
        // Статического «живого объекта настроек» больше нет: он позволял писать настройки
        // и сохранять их мимо того, кто ими владеет, — и этим путём, в частности, режим
        // разработчика, включённый ключом на один запуск, утекал в файл. А ещё «Current»
        // значил в двух местах ровно противоположное: у настроек — живой объект, который
        // правят, у перехвата — снимок, который не правят никогда.

        [XmlIgnore]
        public DateTime? Checked
        {
            get
            {
                if (String.IsNullOrEmpty(UpdateChecked)) return null;
                DateTime t;
                return DateTime.TryParse(UpdateChecked, CultureInfo.InvariantCulture,
                                         DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out t)
                    ? (DateTime?)t : null;
            }
            set { UpdateChecked = value == null ? "" : value.Value.ToString("o", CultureInfo.InvariantCulture); }
        }

        // ---------- хранение ----------

#if MAGICKEYS_TESTS
        internal static readonly string TestFolder = Path.Combine(Path.GetTempPath(), "MagicKeys-" + Guid.NewGuid().ToString("N"));
        public static string Folder { get { return TestFolder; } }
#else
        public static string Folder
        {
            get
            {
                return Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MagicKeys");
            }
        }
#endif

        public static string FilePath { get { return Path.Combine(Folder, "settings.xml"); } }

        // The temporary file and the quarantine path are shared by all snapshots.
        private static readonly object FileSync = new object();

        public static Settings Load()
        {
            lock (FileSync) return LoadLocked();
        }

        // XmlSerializer can wrap a failed stream read in InvalidOperationException.
        internal static bool IsReadFailure(Exception error)
        {
            for (Exception cause = error; cause != null; cause = cause.InnerException)
                if (cause is IOException || cause is UnauthorizedAccessException
                    || cause is System.Security.SecurityException) return true;
            return false;
        }

        // A failed Windows replacement can already have moved the previous .bad file.
        // Keep a sibling backup until the new quarantine is in place.
        internal static void ReplaceQuarantine(string source, string bad, Action<string, string, string> replace)
        {
            string rollback = bad + ".rollback-" + Guid.NewGuid().ToString("N");
            try { replace(source, bad, rollback); }
            catch
            {
                // File.Move never overwrites a destination created by a concurrent writer.
                // If restoration fails, leave the rollback file for recovery.
                if (File.Exists(rollback) && !File.Exists(bad)) File.Move(rollback, bad);
                throw;
            }
            try { File.Delete(rollback); }
            catch (Exception e) { Diag.Log("Could not remove the previous quarantine backup", e); }
        }

        private static Settings LoadLocked()
        {
            bool opened = false;
            try
            {
                using (FileStream fs = File.OpenRead(FilePath))
                {
                    opened = true;
                    var s = (Settings)new XmlSerializer(typeof(Settings)).Deserialize(fs);
                    s.Normalize();
                    return s;
                }
            }
            catch (Exception e)
            {
                if (!opened && (e is FileNotFoundException || e is DirectoryNotFoundException))
                    return new Settings();
                // Молча подсунуть заводские и затереть файл первой же галочкой — значит
                // потерять настройки без единого слова. Испорченное откладываем рядом:
                // разобрать его потом можно, а восстановить из ниоткуда — нет.
                Diag.Log("файл настроек не прочитался", e);
                // Contention or denied access does not imply corrupt XML.
                if (IsReadFailure(e))
                    return new Settings { ReadFailed = true };
                try
                {
                    string bad = FilePath + ".bad";
                    if (File.Exists(bad)) ReplaceQuarantine(FilePath, bad, File.Replace);
                    else File.Move(FilePath, bad);
                    LoadFailed = bad;
                }
                catch (Exception failure)
                {
                    Diag.Log("не удалось отложить файл настроек", failure);
                    return new Settings { ReadFailed = true };
                }
            }
            return new Settings();
        }

        /// <summary>
        /// Куда отложен непрочитанный файл настроек, или пусто. Молчать об этом нельзя:
        /// человек получает заводские настройки и видит, что программа «сбросилась сама»,
        /// — а единственный след до сих пор уходил в журнал, выключенный по умолчанию.
        /// </summary>
        public static string LoadFailed;

        internal bool ReadFailed { get; private set; }

        public void Save()
        {
            // Model discovery may auto-save before the user opens the window.
            if (ReadFailed) return;
            lock (FileSync) SaveLocked();
        }

        private void SaveLocked()
        {
            try
            {
                Directory.CreateDirectory(Folder);
                string tmp = FilePath + ".tmp";
                using (FileStream fs = File.Create(tmp))
                {
                    new XmlSerializer(typeof(Settings)).Serialize(fs, this);
                    // Сбрасываем на диск до подмены: иначе от пропажи питания Replace
                    // не спасает — имя уже новое, а содержимого ещё нет.
                    fs.Flush(true);
                }

                // Replace вместо «удалить и переименовать»: между теми двумя строками
                // настроек не существовало ни под одним именем, и падение ровно там
                // стирало их целиком — человек получал умолчания.
                if (!File.Exists(FilePath)) File.Move(tmp, FilePath);
                else
                {
                    try { File.Replace(tmp, FilePath, null); }
                    catch (Exception e)
                    {
                        // ReplaceFile поддерживают не все файловые системы, а %AppData%
                        // политикой могут увести на сетевой ресурс. Отступаем на старый
                        // способ: он хуже, но молча перестать сохранять настройки —
                        // хуже во много раз.
                        Diag.Log("настройки: подмена файла не удалась, сохраняю по-старому", e);
                        File.Delete(FilePath);
                        File.Move(tmp, FilePath);
                    }
                }
            }
            catch (Exception e) { Diag.Log("настройки не сохранились", e); }
        }

        /// <summary>
        /// Во что превращается физическая клавиша по нынешним настройкам. Одно место
        /// на программу: этот же вопрос задаёт окно, когда рассказывает, где сейчас
        /// живёт ⌘.
        /// </summary>
        public ModKey TargetOf(ModKey phys)
        {
            switch (phys)
            {
                case ModKey.LCtrl: return MapLCtrl;
                case ModKey.RCtrl: return MapRCtrl;
                case ModKey.LWin: return MapLWin;
                case ModKey.LAlt: return MapLAlt;
                case ModKey.RAlt: return MapRAlt;
                case ModKey.RWin: return MapRWin;
                case ModKey.CapsLock: return MapCapsLock;
                default: return phys;
            }
        }

        /// <summary>
        /// Достижим ли этот модификатор хоть какой-нибудь клавишей.
        ///
        /// Спрашивать надо именно так. Перехват узнаёт ⌥ не по надписи, а перебором
        /// зажатых клавиш с вопросом «во что она превращается»: третий уровень работает
        /// и тогда, когда левый Alt живёт на Caps Lock. Правило, смотревшее на одно поле
        /// MapLAlt, резало настройку в работающей раскладке.
        /// </summary>
        public bool Reaches(ModKey target)
        {
            ModKey[] all =
            {
                ModKey.CapsLock, ModKey.LCtrl, ModKey.RCtrl, ModKey.LAlt, ModKey.RAlt,
                ModKey.LWin, ModKey.RWin
            };
            foreach (ModKey phys in all) if (TargetOf(phys) == target) return true;
            return false;
        }

        /// <summary>
        /// Привести настройки в согласие сами с собой.
        ///
        /// Зовут отсюда двое: чтение файла и всякая правка из окна. Файл — единственное
        /// место, откуда приходят значения, которых окно выбрать не даёт: он остался
        /// от прежней версии, его правили руками, запись оборвалась. А окно правит
        /// по полю за раз, и два поля по отдельности законные вместе дают бессмыслицу.
        /// Свести их можно только здесь: список в окне, не найдя своего значения, молча
        /// показывает первый пункт — то есть врёт.
        ///
        /// Правило, которое отменяет выбор человека, обязано быть видно в окне: страница
        /// после правки пересобирается, и переключатель, чей выбор здесь отменили, должен
        /// погаснуть сам. Молча отменённый выбор — это окно, показывающее одно и держащее
        /// другое.
        /// </summary>
        public void Normalize()
        {
            if (FKeys == null || FKeys.Length != MaxFKeys)
            {
                string[] def = DefaultFKeys();
                string[] fixedUp = new string[MaxFKeys];
                for (int i = 0; i < MaxFKeys; i++)
                    fixedUp[i] = (FKeys != null && i < FKeys.Length && FKeys[i] != null) ? FKeys[i] : def[i];
                FKeys = fixedUp;
            }
            if (LayoutBindings == null) LayoutBindings = new LayoutBinding[0];
            if (MacShortcutsOff == null) MacShortcutsOff = new string[0];

            // Заменитель Fn — только то, что предлагает окно. Правый control сюда
            // добавлен вместе с настройкой: у полноразмерных он есть, и на них это
            // единственная свободная клавиша, не занятая ни ⌘, ни ⌥.
            if (FnSubstitute != ModKey.None && FnSubstitute != ModKey.RAlt
                && FnSubstitute != ModKey.RWin && FnSubstitute != ModKey.LWin
                && FnSubstitute != ModKey.RCtrl && FnSubstitute != ModKey.CapsLock)
                FnSubstitute = ModKey.None;

            if (SpaceSearch != SpaceCmd && SpaceSearch != SpaceCtrl && SpaceSearch != SpaceNone)
                SpaceSearch = SpaceCmd;

            // Действия сводим к существующим. Без этого согласие держалось на совпадении:
            // список в окне, не найдя своего значения, показывает первый пункт, а первый
            // пункт — «оставить как есть» лишь потому, что записан первым. Переставили бы
            // две строки в Actions — и список стал бы показывать «яркость меньше» там,
            // где клавиша не делает ничего.
            // Сверяем по коду, а не по null: Get неизвестный код не возвращает пустотой,
            // он отдаёт «оставить как есть». Проверка на null была мёртвой, и файл
            // от прежней версии с переименованным действием проходил нетронутым: список
            // в окне показывал первый пункт, а в файле продолжал лежать прежний код
            // и переписывался при каждом сохранении.
            for (int i = 0; i < FKeys.Length; i++)
                if (Actions.Get(FKeys[i]).Id != FKeys[i]) FKeys[i] = "none";
            if (Actions.Get(NumpadClear).Id != NumpadClear) NumpadClear = "none";
            if (Actions.Get(EjectKey).Id != EjectKey) EjectKey = "none";

            if (UpdateChannel != ChannelStable && UpdateChannel != ChannelDev)
                UpdateChannel = ChannelStable;

            // Заменитель Fn делает одно дело. Прежняя версия сохраняла заменитель вместе
            // с третьим уровнем на той же клавише — и окно показывало «Клавиша Fn»,
            // молча набирая при этом символы третьего уровня. Побеждает Fn: без драйвера
            // до функционального ряда иначе не добраться вовсе.
            //
            // Спрашиваем назначение, а не надпись. Третий уровень даёт всякая клавиша,
            // которая приходит в Windows как ⌥, — и «заменитель Fn на Caps Lock, а Caps
            // Lock приходит правым Alt» воспроизводит тот же конфликт, просто не на той
            // клавише, на которую смотрело прежнее правило.
            if (FnSubstitute != ModKey.None && OptLevel != OptLevel.Off)
            {
                ModKey t = TargetOf(FnSubstitute);
                if (t == ModKey.RAlt || (OptLevel == OptLevel.AnyOption && t == ModKey.LAlt))
                    OptLevel = OptLevel.Off;
            }

            // Третьему уровню нужен Alt — но не обязательно та клавиша, на которой он
            // напечатан. Перехват перебирает зажатые клавиши и спрашивает, во что каждая
            // превращается, так что «правый Alt на Caps Lock» его устраивает. Спрашиваем
            // достижимость, а не поле: прежнее правило резало настройку в раскладке,
            // где она прекрасно работала.
            if (OptLevel == OptLevel.RightOption && !Reaches(ModKey.RAlt)) OptLevel = OptLevel.Off;

            // «Любой ⌥» — это прежде всего про левый: правый и так работает уровнем ниже.
            // Не достать левый Alt ничем — значит обещание перевёрнуто: меню открывать
            // он не перестал, а символов не даёт. Опускаем до правого, если тот достижим.
            if (OptLevel == OptLevel.AnyOption && !Reaches(ModKey.LAlt))
                OptLevel = Reaches(ModKey.RAlt) ? OptLevel.RightOption : OptLevel.Off;

            // Заменителя Fn это не касается вовсе. Перехват отслеживает его по физической
            // клавише, каким бы ни было её назначение, — то есть «правый ⌥ заменяет Fn
            // и приходит в Windows как правый control» работает и было выбрано в окне.
            // Прежнее правило это стирало при следующем запуске, ничего не сказав, — и
            // стирало несимметрично: та же пара на левом ⌘, которую делает готовая схема
            // «⌘ работает как Ctrl», спокойно переживала перезапуск.
        }
    }

    /// <summary>Запуск вместе с Windows — обычная запись в разделе Run текущего пользователя.</summary>
    internal static class Autostart
    {
        private const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string Name = "MagicKeys";

        public static bool Enabled
        {
            get
            {
                try
                {
                    using (RegistryKey k = Registry.CurrentUser.OpenSubKey(Key, false))
                        return k != null && k.GetValue(Name) != null;
                }
                catch { return false; }
            }
        }

        /// <summary>
        /// Поправить запись, если она указывает на файл, которого больше нет.
        ///
        /// Путь записывается в тот миг, когда человек включает переключатель, и больше
        /// не меняется. Включили в переносимой копии, поставили пакетом, папку убрали —
        /// Windows при входе запускает исчезнувший файл, установленная копия не стартует,
        /// а переключатель в настройках всё так же показан включённым. Правим только этот
        /// случай: пока записанный файл на месте, запись не наша, чтобы её переписывать.
        /// </summary>
        public static void FixIfBroken()
        {
            try
            {
                string value;
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(Key, false))
                {
                    if (k == null) return;
                    value = k.GetValue(Name) as string;
                }
                if (String.IsNullOrEmpty(value)) return;

                string exe = value.Trim();
                bool hidden = exe.EndsWith(" --tray", StringComparison.OrdinalIgnoreCase);
                if (hidden) exe = exe.Substring(0, exe.Length - " --tray".Length).Trim();
                if (exe.Length > 1 && exe.StartsWith("\"") && exe.EndsWith("\""))
                    exe = exe.Substring(1, exe.Length - 2);
                if (exe.Length == 0 || File.Exists(exe)) return;

                Diag.Log("автозапуск указывал на исчезнувший файл: " + exe);
                Set(true, hidden);
            }
            catch (Exception e) { Diag.Log("не удалось проверить автозапуск", e); }
        }

        /// <returns>Легло ли в реестр. Ложь — значит переключателю верить нельзя.</returns>
        public static bool Set(bool on, bool hidden)
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(Key))
                {
                    if (k == null) return false;
                    if (on)
                    {
                        string exe = System.Reflection.Assembly.GetEntryAssembly().Location;
                        // «--tray» — только если человек этого просил. Раньше он ставился
                        // всегда, и переключатель «запускаться свёрнутой» при включённом
                        // автозапуске не делал ничего: обещание, которого программа
                        // не исполняла.
                        k.SetValue(Name, "\"" + exe + "\"" + (hidden ? " --tray" : ""));
                    }
                    else if (k.GetValue(Name) != null)
                    {
                        k.DeleteValue(Name, false);
                    }
                }
                return Enabled == on;
            }
            catch (Exception e)
            {
                Diag.Log("автозапуск: запись не удалась", e);
                return false;
            }
        }
    }

    /// <summary>Человеческие названия модификаторов, как они подписаны на клавиатуре Apple.</summary>
    internal static class ModNames
    {
        private static readonly Dictionary<ModKey, string> Map = new Dictionary<ModKey, string>();

        static ModNames()
        {
            Map[ModKey.None] = "Выключить клавишу";
            Map[ModKey.LCtrl] = "Ctrl (левый)";
            Map[ModKey.RCtrl] = "Ctrl (правый)";
            Map[ModKey.LWin] = "Win (левая)";
            Map[ModKey.RWin] = "Win (правая)";
            Map[ModKey.LAlt] = "Alt (левый)";
            Map[ModKey.RAlt] = "Alt (правый)";
            Map[ModKey.LShift] = "Shift (левый)";
            Map[ModKey.RShift] = "Shift (правый)";
            Map[ModKey.CapsLock] = "Caps Lock";
            Map[ModKey.Escape] = "Escape";
        }

        public static string Of(ModKey k)
        {
            string s;
            return Map.TryGetValue(k, out s) ? s : k.ToString();
        }

        public static int VirtualKey(ModKey k)
        {
            switch (k)
            {
                case ModKey.LCtrl: return Vk.LControl;
                case ModKey.RCtrl: return Vk.RControl;
                case ModKey.LWin: return Vk.LWin;
                case ModKey.RWin: return Vk.RWin;
                case ModKey.LAlt: return Vk.LMenu;
                case ModKey.RAlt: return Vk.RMenu;
                case ModKey.LShift: return Vk.LShift;
                case ModKey.RShift: return Vk.RShift;
                case ModKey.CapsLock: return Vk.Capital;
                case ModKey.Escape: return Vk.Escape;
                default: return 0;
            }
        }
    }
}
