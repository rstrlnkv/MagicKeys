// MagicKeys — настройка Apple Magic Keyboard для Windows.
// Copyright (C) 2026 r.strlnkv
// Свободная программа под GNU General Public License v3 или новее; см. LICENSE.

using System;
using System.Reflection;

// Сведения о версии в свойствах файла. Без них Windows показывала «0.0.0.0» и пустое
// описание — и в свойствах .exe, и в диспетчере задач, и в списке автозагрузки, где
// программа опознаётся именно так. Компилятор собирает этот ресурс сам, из атрибутов;
// отдельного файла ресурсов на этой машине нечем собрать.
[assembly: AssemblyTitle("MagicKeys")]
[assembly: AssemblyDescription("Клавиатуры Apple в Windows")]
[assembly: AssemblyProduct("MagicKeys")]
[assembly: AssemblyCompany("r.strlnkv")]
[assembly: AssemblyCopyright("© 2026 r.strlnkv · GNU GPL v3 или новее")]
[assembly: AssemblyVersion(MagicKeys.BuildInfo.Version)]
[assembly: AssemblyFileVersion(MagicKeys.BuildInfo.Version)]

namespace MagicKeys
{
    // Канал установленной сборки. Подписка на обновления хранится отдельно в Settings.
    internal enum BuildChannel { Dev, Beta, Stable }

    /// <summary>Версия EXE и MSI. Номер, ID и канал добавляет build.cmd в BuildInfo.g.cs.</summary>
    internal static partial class BuildInfo
    {
        public const string Version = "0.3.1";
        public const string UpgradeCode = "A32F9840-B221-44E1-85E5-02D76E790FA2";

        internal static Version ProductVersion(string value)
        {
            Version v;
            return System.Version.TryParse(value, out v) && v.Build >= 0 && v.Revision < 0 &&
                   v.Major <= 255 && v.Minor <= 255 && v.Build <= 65535 && v.ToString() == value ? v : null;
        }
    }
}
