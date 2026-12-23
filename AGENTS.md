# AGENTS.md

Инструкции для ИИ-агентов, работающих с этим репозиторием. Это личный конфиг Neovim (`red-nvim`), а не плагин и не библиотека.

## Окружение

- Linux (Fedora), zsh, Neovim 0.11.6. Конфиг рассчитан на `~/.config/nvim`.
- `lazy.nvim` устанавливается в `~/.local/share/nvim/lazy`, Mason-пакеты — в `~/.local/share/nvim/mason`.
- Цветовая схема `red` — системный файл `/usr/share/nvim/runtime/colors/red.vim` (копируется из `for_copy/red.vim`, см. README). В репозитории её нет, не искать.
- В `init.lua` отключён `vim.deprecate`, поэтому устаревшие API молча работают. В новом коде всё равно использовать актуальные (`vim.opt`, `vim.bo`, `vim.keymap.set`).

## Точка входа и порядок загрузки

`init.lua` вызывает по порядку: `require("lazy.loader")`, `require("kernel.configs")`, `require("kernel.auto_funcs")`, `require("kernel.mappings")`.

`lua/lazy/loader.lua`:

1. Клонирует `lazy.nvim`, если его нет, и добавляет в `rtp`.
2. Сканирует `lua/lazy/plugins/*.lua`, читает каждый через `dofile` и берёт `spec[1]` как ключ. **Каждый файл в `plugins/` должен возвращать один spec-таблицу плагина, а не список.**
3. Добавляет spec'и из `lua/lazy/others.lua` (там возвращается массив). Если имя плагина уже есть в `plugins/`, побеждает файл из `plugins/`.
4. Вызывает `lazy.setup`, затем `require("lazy.setups")`.
5. Отдельно поднимает `presence` и `codestats` через `dofile` личных файлов `lua/lazy/editme/presence.lua` и `codestats.lua` (не через `require`, так задумано).

## Карта репозитория

| Путь | Назначение |
| --- | --- |
| `init.lua` | Точка входа, порядок require. |
| `lua/kernel/configs.lua` | Базовые опции Neovim, colorscheme `red`, отступы, поиск, клипборд. |
| `lua/kernel/auto_funcs.lua` | Autocmd'ы (`BufReadPost`, форматирование JSON через biome на `BufWritePre`, python-отступы) и `SetColor`. |
| `lua/kernel/mappings.lua` | Глобальные маппинги (`leader` = пробел). |
| `lua/lazy/loader.lua` | Сборка и запуск `lazy.nvim`. |
| `lua/lazy/plugins/*.lua` | По файлу на плагин: `ale`, `bufferline`, `gitsigns`, `neogen`, `nvim-lspconfig`, `nvim-tree`, `nvim-ufo`, `toggleterm`, `trouble`, `whichkey`. |
| `lua/lazy/others.lua` | Spec'и остальных плагинов (treesitter, cmp, telescope, dashboard, lualine, todo-comments, comment, colorizer и т.д.). |
| `lua/lazy/setups.lua` | Императивные `require(...).setup(...)` после `lazy.setup`: luau-lsp, todo-comments, mini, mason, lualine, dashboard, Comment, colorizer, nvim-cmp, cellular-automaton; часть глобальных keymap'ов диагностики. |
| `lua/codestats/init.lua`, `lua/codestats/filetypes.lua` | Собственный локальный клиент Code::Stats: считает только реальные нажатия через `vim.on_key` (по `typed`, посимвольно), отбрасывает макросы (`reg_executing`), автоповторы (`repeat_window_ms`, по умолчанию 50 мс) и синтетический ввод (обёртки `nvim_feedkeys`/`nvim_input`/`nvim_paste`/`vim.fn.feedkeys`), копит XP по языкам, шлёт пульсы на codestats.net и отдаёт статистику сессии для lualine. Внешний плагин `codestats.nvim` не используется. |
| `lua/lazy/editme/presence_default.lua`, `codestats_default.lua` | Шаблоны личных конфигов. |
| `lua/lazy/editme/presence.lua`, `codestats.lua` | Личные файлы, в `.gitignore`; создаются копированием `_default` (см. README). Не коммитить, не перезаписывать без нужды. |
| `for_copy/` | Файлы для ручного копирования при установке: `red.vim` -> runtime colors, `luau1.lua`/`luau2.lua` -> конфиги neogen, `api-docs.json` и `globalTypes.PluginSecurity.d.luau` -> luau-lsp (команды в README). Правка здесь не применяется автоматически. |
| `lazy-lock.json` | Генерируется `lazy.nvim`; вручную не редактировать. |
| `README.md` | Установка, post-install копирование, список плагинов. |

## Правила изменений

- Отступы: табы (`expandtab=false`, `tabstop=4`, `shiftwidth=4`, `softtabstop=0`). Исключение — Python: `auto_funcs.lua` включает там `expandtab` и 4 пробела. Не переформатировать чужие файлы целиком.
- Конфиг плагина держать в его `lua/lazy/plugins/<name>.lua` (`opts`, `keys`), общие/императивные setup'ы — в `lua/lazy/setups.lua`, базовые опции — в `lua/kernel/configs.lua`, глобальные маппинги — в `lua/kernel/mappings.lua`, autocmd'ы — в `lua/kernel/auto_funcs.lua`.
- Клавиши задавать через `vim.keymap.set` с `desc`; для lazy-плагинов — через поле `keys` в spec.
- Некоторые маппинги продублированы в `plugins/*.lua` и `kernel/mappings.lua` (например, neogen). При изменении проверять оба места: `mappings.lua` загружается позже и может перекрыть плагин.
- LSP-серверы перечислены в `lua/lazy/plugins/nvim-lspconfig.lua` (`vim.lsp.config` + `vim.lsp.enable`); линтеры/фиксеры для ALE — в `lua/lazy/plugins/ale.lua`. Не включать один и тот же сервер в оба места без необходимости.
- Не редактировать установленные плагины в `~/.local/share/nvim/lazy` и пакеты Mason — изменения только в этом репозитории (исключение — `for_copy/`, но там копирование ручное по README).
- Секреты (`codestats.lua` с `api_key`, личный `presence.lua`) не коммитить и не выводить в лог.
- Новый плагин: отдельный файл `lua/lazy/plugins/<name>.lua`, возвращающий один spec; мелкие/без отдельной настройки — в `others.lua`.
- Комментарии на русском или английском допустимы; придерживаться стиля конкретного файла.

## Проверка

Быстрая проверка синтаксиса всех Lua-файлов (не запускает плагины):

```sh
nvim --headless -u NONE -i NONE -n -c "lua for _, f in ipairs(vim.fn.glob('lua/**/*.lua', false, true)) do assert(loadfile(f), f) end; assert(loadfile('init.lua')); print('SYNTAX_OK')" -c qa
```

- Полный `nvim --headless -u init.lua +qa` в текущем окружении падает в `require("presence").setup` (`loader.lua:45`, `attempt to perform arithmetic on a nil value`), плюс в песочнице бывает read-only `shada`/`/run/user`. Это не регрессия от правки конфига; смоук-тест делать в обычной интерактивной сессии `nvim`.
- `luacheck` из Mason сейчас не запускается (`/usr/bin/lua: version mismatch: app. needs 505.0, Lua core provides 504.0`). `.luacheckrc` существует, но полагаться на него как на проверку нельзя.
- `stylua` установлен, но `stylua --check lua/ init.lua` уже возвращает ошибку на существующем коде; форматировать точечно, не массово.
- `stylua --check <file>` для отдельного файла и `git diff` перед завершением обязательны; в `git status` не должно быть посторонних файлов.

## Git

- Работать маленькими диффами, не откатывать чужие незакоммиченные изменения.
- Сообщение коммита — по стилю истории (`t`, `up: ...`, `M: ...`, `fixup! ...`), но если пользователь просил конкретное — следовать ему.
