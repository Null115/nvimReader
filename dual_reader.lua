-- dual_reader.lua
-- Translate visual selection (German → English) using DeepL and show result in a floating window.

local M = {}

M.config = {
    target_lang = "EN",
    api_key_env = "DEEPL_API_KEY",
    curl_cmd = "curl",
    deepl_url = "https://api-free.deepl.com/v2/translate",
    float = {
        relative = "cursor",
        row = 1,
        col = 0,
        width = 60,
        height = 12,
        style = "minimal",
        border = "rounded",
        enter = true,
    },
    keymap = {
        mode = "v",
        lhs = "<leader>tr",
        opts = { noremap = true, silent = true, desc = "Translate selection (DeepL)" },
    },
    max_chars = 5000,
}

function M.setup(user_config)
    if user_config then
        M.config = vim.tbl_deep_extend("force", M.config, user_config)
    end

    if M.config.keymap and M.config.keymap.lhs then
        vim.keymap.set(
            M.config.keymap.mode or "v",
            M.config.keymap.lhs,
            function() M.translate_visual() end,
            M.config.keymap.opts or { noremap = true, silent = true }
        )
    end
end

-- Get visual selection
local function get_visual_selection()
    local s_pos = vim.fn.getpos("'<")
    local e_pos = vim.fn.getpos("'>")
    local s_row, s_col = s_pos[2], s_pos[3]
    local e_row, e_col = e_pos[2], e_pos[3]

    if not (s_row and e_row) then return "" end
    if s_row > e_row or (s_row == e_row and s_col > e_col) then
        s_row, e_row = e_row, s_row
        s_col, e_col = e_col, s_col
    end

    local lines = vim.api.nvim_buf_get_lines(0, s_row - 1, e_row, false)
    if #lines == 0 then return "" end

    lines[1] = string.sub(lines[1], s_col)
    lines[#lines] = string.sub(lines[#lines], 1, e_col)
    return table.concat(lines, "\n")
end

-- Create floating window
local function create_floating(buf_lines, opts)
    local cfg = vim.tbl_deep_extend("force", M.config.float, opts or {})
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_option(buf, "bufhidden", "wipe")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, buf_lines or {})

    local win_opts = {
        relative = cfg.relative,
        width = cfg.width,
        height = cfg.height,
        row = cfg.row,
        col = cfg.col,
        style = cfg.style,
        border = cfg.border,
    }

    local win = vim.api.nvim_open_win(buf, cfg.enter, win_opts)
    vim.api.nvim_win_set_option(win, "wrap", true)
    vim.api.nvim_buf_set_option(buf, "modifiable", false)
    return { buf = buf, win = win }
end

-- Parse DeepL JSON
local function parse_deepl_json(json_text)
    local ok, decoded = pcall(vim.fn.json_decode, json_text)
    if not ok or not decoded or not decoded.translations or not decoded.translations[1] then
        return nil, "Invalid JSON"
    end
    return decoded.translations[1].text
end

-- Perform translation
local function perform_translation(text, on_done)
    local api_key = os.getenv(M.config.api_key_env)
    if not api_key or api_key == "" then
        vim.notify("DualReader: DEEPL_API_KEY not set.", vim.log.levels.ERROR)
        return
    end

    local args = {
        M.config.curl_cmd,
        "-s", "-X", "POST",
        M.config.deepl_url,
        "-H", "Authorization: DeepL-Auth-Key " .. api_key,
        "--data-urlencode", "text=" .. vim.fn.shellescape(text),
        "-d", "source_lang=DE",
        "-d", "target_lang=" .. M.config.target_lang,
    }

    local stdout, stderr = {}, {}

    vim.fn.jobstart(args, {
        stdout_buffered = true,
        stderr_buffered = true,
        on_stdout = function(_, data)
            if data then
                for _, line in ipairs(data) do
                    if line ~= "" then table.insert(stdout, line) end
                end
            end
        end,
        on_stderr = function(_, data)
            if data then
                for _, line in ipairs(data) do
                    if line ~= "" then table.insert(stderr, line) end
                end
            end
        end,
        on_exit = function(_, exit_code)
            vim.schedule(function()
                if exit_code ~= 0 then
                    vim.notify("DeepL failed: " .. table.concat(stderr, "\n"), vim.log.levels.ERROR)
                    return
                end
                local translation, err = parse_deepl_json(table.concat(stdout, "\n"))
                if not translation then
                    vim.notify("Failed to parse DeepL response: " .. (err or "?"), vim.log.levels.ERROR)
                    return
                end
                on_done(translation)
            end)
        end,
    })
end

-- Translate visual selection
function M.translate_visual()
    local selection = get_visual_selection()
    if selection == "" then
        vim.notify("DualReader: No visual selection.", vim.log.levels.WARN)
        return
    end
    if #selection > M.config.max_chars then
        vim.notify("Selection too long (max " .. M.config.max_chars .. " chars)", vim.log.levels.WARN)
        return
    end

    local working = create_floating({ "Translating..." }, { width = 25, height = 1, enter = false })

    perform_translation(selection, function(translation)
        if vim.api.nvim_win_is_valid(working.win) then
            pcall(vim.api.nvim_win_close, working.win, true)
        end

        local lines = {}
        for s in translation:gmatch("[^\r\n]+") do table.insert(lines, s) end
        if #lines == 0 then lines = { translation } end

        local f = create_floating(lines, {
            width = math.min(80, math.floor(vim.o.columns * 0.5)),
            height = math.min(#lines + 2, M.config.float.height),
            enter = true
        })

        -- Close floating window with q
        vim.keymap.set("n", "q", function()
            if vim.api.nvim_win_is_valid(f.win) then pcall(vim.api.nvim_win_close, f.win, true) end
        end, { buffer = f.buf, noremap = true, silent = true })

        -- Close floating window with Esc
        vim.keymap.set("n", "<Esc>", function()
            if vim.api.nvim_win_is_valid(f.win) then pcall(vim.api.nvim_win_close, f.win, true) end
        end, { buffer = f.buf, noremap = true, silent = true })
    end)
end

-- Optional: Translate arbitrary text
function M.translate_text(text)
    if not text or text == "" then
        vim.notify("DualReader: empty text.", vim.log.levels.WARN)
        return
    end

    perform_translation(text, function(translation)
        local lines = {}
        for s in translation:gmatch("[^\r\n]+") do table.insert(lines, s) end
        if #lines == 0 then lines = { translation } end

        local buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        local width = math.min(80, math.floor(vim.o.columns * 0.5))
        local height = math.min(15, #lines + 2)
        local win = vim.api.nvim_open_win(buf, true, {
            relative = "cursor",
            width = width,
            height = height,
            row = 1,
            col = 0,
            style = "minimal",
            border = "rounded",
        })
        vim.keymap.set("n", "q", function()
            vim.api.nvim_win_close(win, true)
        end, { buffer = buf, silent = true })
        vim.keymap.set("n", "<Esc>", function()
            vim.api.nvim_win_close(win, true)
        end, { buffer = buf, silent = true })
    end)
end

return M

