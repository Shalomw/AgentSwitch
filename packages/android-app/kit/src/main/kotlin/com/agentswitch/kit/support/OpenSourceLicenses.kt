package com.agentswitch.kit.support

/**
 * Settings › About › 开源许可: the libraries a release carries and the license texts each goes with, read from the app's
 * `assets/licenses/libraries.txt` (one `group:name:version`, a tab, then the names of the texts, space-separated; `#`
 * starts a comment). The build checks that list against the release's own libraries (`:app:checkOpenSourceLicenses`).
 */
object OpenSourceLicenses {
    /** One library: its Maven coordinates and the texts (files of `assets/licenses`, without `.txt`) shown for it. */
    data class Library(val group: String, val name: String, val version: String, val texts: List<String>) {
        val coordinate: String get() = "$group:$name:$version"
        /** The licenses proper; the rest are notices that go with them. */
        val licenses: List<String> get() = texts.filterNot { isNotice(it) }
        val notices: List<String> get() = texts.filter { isNotice(it) }
    }

    /** The libraries of one Maven group in a section, with their versions: `activity, activity-ktx · 1.12.4`. */
    data class Package(val group: String, val libraries: List<Library>) {
        val line: String get() {
            val versions = libraries.map { it.version }.distinct()
            return if (versions.size == 1) libraries.joinToString(", ") { it.name } + " · " + versions.single()
            else libraries.joinToString(", ") { "${it.name} ${it.version}" }
        }
    }

    /**
     * A group of the page: the libraries under the same licenses, or the terminal's (Termux's terminal-view and
     * terminal-emulator), which open the page; the notices any of them carries are shown with them.
     */
    data class Section(val title: String, val termux: Boolean, val licenses: List<String>, val notices: List<String>, val packages: List<Package>) {
        val count: Int get() = packages.sumOf { it.libraries.size }
    }

    const val TERMUX_GROUP = "com.github.termux.termux-app"

    fun isNotice(text: String) = text.startsWith("NOTICE")

    /** What a text is called on the page. */
    fun title(text: String): String = when (text) {
        "Apache-2.0" -> "Apache License 2.0"
        "BSD-3-Clause-libyuv" -> "BSD 3-Clause · libyuv"
        "BSD-3-Clause-protobuf" -> "BSD 3-Clause · Protocol Buffers"
        "MIT-checker-qual" -> "MIT · Checker Framework"
        "NOTICE-jakarta-inject" -> "NOTICE · Jakarta Dependency Injection"
        "NOTICE-android-terminal-emulator" -> "NOTICE · Android Terminal Emulator"
        else -> text
    }

    /** The list's libraries; a line that is not `coordinate<TAB>texts` with three parts to the coordinate is left out. */
    fun parse(list: String): List<Library> = list.lineSequence().map { it.trim() }
        .filter { it.isNotEmpty() && !it.startsWith("#") }
        .mapNotNull { line ->
            val parts = line.split('\t')
            val coordinate = parts[0].trim().split(':')
            val texts = parts.getOrNull(1)?.trim()?.split(' ')?.filter { it.isNotEmpty() }.orEmpty()
            if (parts.size != 2 || coordinate.size != 3 || coordinate.any { it.isEmpty() } || texts.isEmpty()) null
            else Library(coordinate[0], coordinate[1], coordinate[2], texts)
        }.toList()

    /**
     * The page's groups: the terminal's first, then one for each set of licenses, the most libraries first; in each the
     * libraries by Maven group, in order.
     */
    fun sections(libraries: List<Library>): List<Section> {
        val (termux, rest) = libraries.partition { it.group == TERMUX_GROUP }
        fun packages(of: List<Library>) = of.groupBy { it.group }.toSortedMap().map { (group, libs) -> Package(group, libs.sortedBy { it.name }) }
        fun notices(of: List<Library>) = of.flatMap { it.notices }.distinct()
        val terminal = if (termux.isEmpty()) emptyList() else listOf(
            Section("Termux terminal-view", true, termux.flatMap { it.licenses }.distinct(), notices(termux), packages(termux)),
        )
        val byLicenses = rest.groupBy { it.licenses }.map { (licenses, libs) ->
            Section(licenses.joinToString(" + ") { title(it) }, false, licenses, notices(libs), packages(libs))
        }.sortedWith(compareByDescending<Section> { it.count }.thenBy { it.title })
        return terminal + byLicenses
    }
}
