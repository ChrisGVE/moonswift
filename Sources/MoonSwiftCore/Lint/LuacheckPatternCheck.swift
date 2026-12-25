// File: Sources/MoonSwiftCore/Lint/LuacheckPatternCheck.swift
// Location: MoonSwiftCore/Lint/
// Role: Adds a pattern-syntax check to luacheck's own validation of the options
//       `ignore`, `enable` and `only` (issue #40).
//
//       luacheck validates the options of a `-- luacheck:` comment and reports
//       an invalid one as finding 021, then lints the rest of the file. It does
//       not check that a pattern is a valid Lua pattern: a malformed one raises
//       an error later, in the middle of the filtering, and the whole pass is
//       lost. With this check such a comment becomes a finding 021 as well.
//
//       The vendored files stay unchanged; the check wraps the validators in
//       the table `options.all_options`, which luacheck reads on every pass.
//
// Upstream: LuacheckLoader (the preload shim must be installed first)
// Downstream: LintService.prewarm

import LuaSwift

/// Make luacheck report malformed patterns in inline options as finding 021.
///
/// Call it once per engine, after `installLuacheckPreloadShim`.
func installLuacheckPatternCheck(engine: LuaEngine) throws {
    try engine.run(luacheckPatternCheckSource)
}

/// `string.match` parses a pattern only as far as the subject matches, so a
/// trial match cannot tell whether a pattern is well formed. `pattern_error`
/// therefore walks through the syntax itself (Lua 5.4 manual, §6.4.1).
let luacheckPatternCheckSource = #"""
    local options = require("luacheck.options")

    local MAX_CAPTURES = 32 -- LUA_MAXCAPTURES

    -- Returns the index after the character class at `i`, or nil and the error.
    local function class_end(pattern, i)
        local char = pattern:sub(i, i)

        if char == "%" then
            if i == #pattern then
                return nil, "malformed pattern (ends with '%')"
            end

            return i + 2
        elseif char ~= "[" then
            return i + 1
        end

        i = i + 1

        if pattern:sub(i, i) == "^" then
            i = i + 1
        end

        -- The first character of a set belongs to it, even if it is "]".
        repeat
            if i > #pattern then
                return nil, "malformed pattern (missing ']')"
            end

            i = i + (pattern:sub(i, i) == "%" and 2 or 1)
        until pattern:sub(i, i) == "]"

        return i + 1
    end

    -- Returns what is wrong with the syntax of a Lua pattern, or nil.
    local function pattern_error(pattern)
        local i = pattern:sub(1, 1) == "^" and 2 or 1
        local closed = {} -- for each capture, whether its ")" was seen

        while i <= #pattern do
            local char, next_char = pattern:sub(i, i), pattern:sub(i + 1, i + 1)
            local err

            if char == "(" then
                if #closed == MAX_CAPTURES then
                    return "too many captures"
                end

                local is_position = next_char == ")"
                table.insert(closed, is_position)
                i = i + (is_position and 2 or 1)
            elseif char == ")" then
                local open = #closed

                while closed[open] do
                    open = open - 1
                end

                if open == 0 then
                    return "invalid pattern capture"
                end

                closed[open] = true
                i = i + 1
            elseif char == "%" and next_char == "b" then
                if i + 3 > #pattern then
                    return "missing arguments to '%b'"
                end

                i = i + 4
            elseif char == "%" and next_char == "f" then
                if pattern:sub(i + 2, i + 2) ~= "[" then
                    return "missing '[' after '%f' in pattern"
                end

                i, err = class_end(pattern, i + 2)
            elseif char == "%" and next_char:find("%d") then
                if not closed[tonumber(next_char)] then
                    return "invalid capture index %" .. next_char
                end

                i = i + 2
            else
                i, err = class_end(pattern, i)

                if i and pattern:sub(i, i):find("[*+?-]") then
                    i = i + 1
                end
            end

            if err then
                return err
            end
        end

        for _, is_closed in ipairs(closed) do
            if not is_closed then
                return "unfinished capture"
            end
        end
    end

    -- An option value is "code", "name" or "code/name"; luacheck matches the
    -- two parts separately.
    local function option_error(value)
        local slash = value:find("/", 1, true)

        if slash then
            return pattern_error(value:sub(1, slash - 1)) or pattern_error(value:sub(slash + 1))
        end

        return pattern_error(value)
    end

    for _, name in ipairs({ "ignore", "enable", "only" }) do
        local validate = options.all_options[name]

        options.all_options[name] = function(values, stds)
            local ok, err = validate(values, stds)

            if not ok then
                return ok, err
            end

            for _, value in ipairs(values) do
                err = option_error(value)

                if err then
                    return false, ("'%s': %s"):format(value, err)
                end
            end

            return true
        end
    end
    """#
