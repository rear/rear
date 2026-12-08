---
name: rear-coding-style
description: Apply Relax-and-Recover (ReaR) Bash coding conventions when writing, changing, or reviewing code in this repository.
---

# ReaR Coding Style

Use this skill when creating, modifying, or reviewing ReaR shell code. The goal is to make code understandable and maintainable so contributors can safely fix and extend it later. The existing codebase is not fully consistent with every recommendation; follow these conventions for new or substantially changed code without doing unrelated style-only rewrites.

The source of these recommendations is the [ReaR Coding Style wiki](https://github.com/rear/rear/wiki/Coding-Style).

## Readability and intent

- Choose descriptive names that distinguish the kind of resource or operation. Prefer `boot_partition` or `bootloader_install_device` over ambiguous names such as `device`, and avoid one-letter names.
- Use intermediate variables with meaningful names instead of hiding a multi-step operation in a dense command substitution or pipeline.
- Use functions to isolate coherent, independently understandable behavior. Do not split code into artificial fragments.
- Explain the intent and the reason for non-obvious behavior in comments. Link to a relevant issue or stable public reference when it explains a constraint or special implementation.
- Prefer straightforward, generic code that works across supported Linux systems. Preserve backward compatibility and avoid regressions.

## Bash formatting and syntax

- ReaR requires Bash 4. Use ASCII-only text in scripts and documentation.
- Indent with spaces, normally four per level; never use tabs. Keep block statements such as `if CONDITION ; then` on one line.
- Use `$( COMMAND )` for command substitution, not backticks. Use spaces in expansions and arithmetic when that improves readability.
- Avoid compressed `&&` and `||` one-liners. Prefer `if` blocks, except for simple failure handling such as `COMMAND || Error "meaningful message"` when it is clearer.
- Use `[[ ... ]]` where Bash pattern matching or conditional features require it; otherwise use `test` or `[ ... ]`. Use `(( ... ))` for numeric comparisons.
- Parenthesize `case` patterns, for example `(PATTERN)`, to make matching delimiters work reliably in editors.
- Return early from sourced scripts when the work is unnecessary or complete. ReaR scripts under `usr/share/rear/` are sourced from `Source()`, so use `return`, not `exit`, for these early paths.

## Variables and functions

- Use uppercase names for variables shared across scripts. Use lowercase names for function-local variables and declare them with `local`.
- Use braces only when needed for unambiguous expansion or readability, such as `${VALUE:-default}` or `PREFIX${VALUE}.SUFFIX`.
- Do not combine `local` with command substitution or a fallible assignment. Declare the local first, then assign and handle failure explicitly:

  ```bash
  local result
  result="$( COMMAND )" || Error "COMMAND failed"
  ```

  This avoids masking a failing command's status.
- Append to strings with `STRING+="..."` and to arrays with `ARRAY+=( ... )`. When prepending array elements, preserve existing elements with `"${ARRAY[@]}"`.
- Define functions with the `function` keyword. Use lowercase names with underscores.
- Declare function-local variables with `local`. For helper functions intended only for one script or one enclosing function, unset them with `unset -f` when their work is complete, including before returning on failure.

## Errors and ReaR helpers

- Do not let code blindly continue after a failure that makes later work unsafe or misleading. Check mandatory conditions early and report failures with ReaR's `Error "meaningful error message"`; use `BugError` for violated internal assumptions.
- During development or substantial script overhauls, `set -ue` and `set -o pipefail` can help expose errors. Do not enable these options as a general runtime policy: they can cause regressions for ReaR users. If a script temporarily changes Bash flags or options, restore ReaR's defaults with `apply_bash_flags_and_options_commands "$DEFAULT_BASH_FLAGS_AND_OPTIONS_COMMANDS"`.
- Reuse existing helpers in `usr/share/rear/lib/` rather than reimplementing common behavior. For example, use `is_true`/`is_false` for boolean values and `mathlib_calculate` for calculations that may exceed Bash's integer range.
- ReaR sets `nullglob` and `extglob`. Consider the effect of unmatched patterns, empty arrays, blank values, and empty optional arguments. Quote path and data values to prevent splitting or accidental glob expansion; only leave a value unquoted when ReaR intentionally needs an empty optional argument to disappear (for example, empty verbosity options).
- Be especially careful with empty arrays and glob patterns: an unmatched pattern can disappear, leaving a command such as `grep PATTERN` reading from standard input. Validate values or quote expansions as appropriate to the intended behavior.

## Workarounds and compatibility

Dirty hacks are acceptable when needed to make ReaR work on real supported systems, but document them explicitly:

- Mark the relevant code with the words `dirty hack`.
- Explain what it works around and why, with a related issue or stable public URL when available.
- Handle foreseeable failure cases with meaningful errors.
- Ensure the workaround does not cause regressions on systems that do not need it.

Keep behavior compatible across older and newer systems and Linux distributions. Prefer simple, portable behavior; use clearly separated cases where system differences make a single generic implementation unreliable.

## Logging, streams, and interaction

- Put diagnostic output useful for troubleshooting in ReaR's log. Use ReaR logging functions such as `Log`, `LogPrint`, and `LogPrintError` rather than emitting routine command output directly to the user's terminal.
- Avoid discarding command output without reason: in debug modes it is captured in the log and can help identify root causes. Suppress genuinely useless or excessively noisy output when appropriate.
- ReaR saves the original stdin, stdout, and stderr as file descriptors 6, 7, and 8. Use the intended input/output helpers in `usr/share/rear/lib/_input-output-functions.sh` where possible. If a command must interact directly with the user's terminal, pass through the required original descriptors, for example `0<&6 1>&7 2>&8`.
- Ensure ReaR can run unattended. Prefer non-interactive or force options for tools that may prompt. For necessary user dialogs, use `UserInput` and support its predefined `USER_INPUT` values; reserve direct terminal interaction for tools that cannot be automated.
