{
  config,
  inputs,
  lib,
  pkgs,
  homeDir,
  dotfilesPath,
  link,
  ...
}:

# Host-only home config: the agent launcher, Claude profiles, VM and service
# setup. The Linux agent containers import common.nix without this.
let
  qwen3AsrModel = import ./qwen3-asr.nix { inherit pkgs; };
  # Same derivation that puts `devc` on PATH; `agent` stages its templates.
  # Audit runs the Nix-built image; fleet still builds its Dockerfile.
  images = { inherit ((import ../container { inherit inputs; }).pins) audit; };
  devc = pkgs.callPackage ../packages/devc.nix { inherit images; };
  hostFiles = {
    ".colima/default/colima.yaml" = {
      source = link "config/colima/colima.yaml";
      # colima writes this file itself; force past any real file / stale backup
      # so activation never aborts on a clobber collision.
      force = true;
    };
    # The separate VM `agent audit` runs in.
    ".colima/audit/colima.yaml" = {
      source = link "config/colima/audit.yaml";
      force = true;
    };
    ".config/alacritty/alacritty.toml".source = link "config/alacritty/alacritty.toml";
    ".config/git/allowed_signers".source = link "config/git/allowed_signers";
    ".gitconfig".source = link "config/git/gitconfig";
    # Codex's user-level skill and instruction paths, pointed at the shared Claude tree.
    ".agents/skills" = sharedLink "skills";
    ".codex/AGENTS.md" = sharedLink "CLAUDE.md";
    # Keep guidance in the checkout. Home Manager backs up the old real file
    # on migration; the clients keep their existing shared-tree links.
    ".claude-shared/CLAUDE.md".source = link "config/agents/CLAUDE.md";
  };
  # Multi-account Claude Code: each profile is an isolated CLAUDE_CONFIG_DIR
  # holding its own credentials and session state. `main` deliberately *is*
  # ~/.claude, so a bare `claude` and `ccm` are the same account and the
  # pre-profiles history/plugins/tasks keep working untouched.
  # (programs.claude-code rejected: single config dir, read-only settings.json.)
  claudeProfiles = {
    main = {
      dir = "${homeDir}/.claude";
      keychainService = "claude-code-oauth";
    };
    alt = {
      dir = "${homeDir}/.claude-profiles/alt";
      keychainService = "claude-code-oauth-alt";
    };
  };
  claudeProfileDirs = lib.mapAttrs (_: profile: profile.dir) claudeProfiles;
  claudeProfileKeychainServices = lib.mapAttrs (_: profile: profile.keychainService) claudeProfiles;
  # Explicit, not `lib.head`: attrNames sorts alphabetically, which would make
  # ccuse's unset-vs-export default land on alt.
  claudeDefaultProfile = "main";
  # Also hardcoded in the config/agent-devcontainer/*.devcontainer.json mounts.
  claudeSharedDir = "${homeDir}/.claude-shared";
  # force + the flake's backupFileExtension move pre-existing real files to *.hm-backup.
  sharedLink = item: {
    source = config.lib.file.mkOutOfStoreSymlink "${claudeSharedDir}/${item}";
    force = true;
  };
  claudeSharedDirs = [
    "commands"
    "agents"
    "skills"
  ];
  claudeSharedItems = claudeSharedDirs ++ [ "CLAUDE.md" ];
  codexSkillsPython = pkgs.python3.withPackages (ps: [ ps.tomlkit ]);
  # Rings the tmux pane's terminal; hooks have no controlling tty of their own.
  claudeBellHook = {
    type = "command";
    command = ''if [ -n "$TMUX_PANE" ]; then printf '\a' > "$(tmux display-message -p -t "$TMUX_PANE" '#{pane_tty}')"; fi'';
  };
  # Account-agnostic settings, re-asserted into every profile's own
  # settings.json on activation (see claudeSettingsMerge). Keys deliberately
  # absent here — model, theme, enabledPlugins — stay per-profile and remain
  # freely editable via /config, since plugins are installed per config dir and
  # the accounts want different models.
  claudeSharedSettings = {
    alwaysThinkingEnabled = false;
    editorMode = "vim";
    effortLevel = "high";
    agentPushNotifEnabled = true;
    skipAutoPermissionPrompt = true;
    skipWorkflowUsageWarning = true;
    switchModelsOnFlag = true;
    tui = "default";
    # Mirrors the user-selected synced skills in codex-skill-exclusions.json.
    # Full names: the bare name of a synced skill can be reserved.
    skillOverrides = lib.genAttrs (map (name: "anthropic-skills:${name}") [
      "docx"
      "morning"
      "pdf"
      "pptx"
      "setup-writing-style"
      "xlsx"
    ]) (_: "off");
    # CLAUDE.md requires per-action approval for identifying or private outbound
    # data, including web queries. Generic public web reads need no blanket ask.
    # Arrays replace on merge; this list replaces per-profile permissions.ask.
    permissions.ask = [
      "Artifact"
      "Bash(curl:*)"
      "Bash(wget:*)"
      "Bash(git push:*)"
      "Bash(gh:*)"
      "mcp__claude_ai_Notion"
      "mcp__claude_ai_Gmail"
      "mcp__claude_ai_Google_Drive"
      "mcp__claude_ai_Google_Calendar"
      "mcp__claude_ai_Claude_Docs"
    ];
    hooks = {
      Stop = [ { hooks = [ claudeBellHook ]; } ];
      Notification = [
        {
          matcher = "permission_prompt|elicitation_dialog";
          hooks = [ claudeBellHook ];
        }
      ];
    };
  };
  # Read only by claudeSettingsMerge, straight from the store.
  claudeSharedSettingsFile = pkgs.writeText "claude-shared-settings.json" (
    builtins.toJSON claudeSharedSettings
  );
  # home.file keys are relative to $HOME, so strip the prefix back off —
  # loudly, since removePrefix is a silent no-op on non-matching input.
  claudeRelative =
    path:
    if lib.hasPrefix "${homeDir}/" path then
      lib.removePrefix "${homeDir}/" path
    else
      throw "claude dir ${path} is outside ${homeDir}";
  claudeProfileFiles = lib.listToAttrs (
    lib.concatMap (
      dir:
      map (item: {
        name = "${claudeRelative dir}/${item}";
        value = sharedLink item;
      }) claudeSharedItems
    ) (lib.attrValues claudeProfileDirs)
  );
  # cc<first letter> per profile: ccm/cca — the only launchers; no bare `cc`,
  # which would shadow the C compiler. Kept next to claudeProfileDirs so a
  # profile rename can't leave a stale alias behind.
  agent = pkgs.callPackage ../packages/agent.nix {
    inherit devc dotfilesPath images;
    profiles = claudeProfileKeychainServices;
    defaultProfile = claudeDefaultProfile;
  };
  claudeProfileAliases = lib.mapAttrs' (
    profile: _: lib.nameValuePair "cc${lib.substring 0 1 profile}" "_claude_launch ${profile}"
  ) claudeProfileDirs;
  # An executable form of `cca`, for tools such as roborev that take a command.
  claudeAlt = pkgs.writeShellScriptBin "claude-alt" ''
    CLAUDE_CONFIG_DIR=${lib.escapeShellArg claudeProfileDirs.alt} exec claude "$@"
  '';
in
{
  home = {
    packages = import ../packages-workstation.nix { inherit pkgs devc; } ++ [
      agent
      claudeAlt
    ];

    sessionVariables = {
      # colima.yaml is repo-managed (see commonFiles); stop `colima start`
      # writing its effective config back through the symlink.
      COLIMA_SAVE_CONFIG = "false";
    };

    file =
      hostFiles
      // claudeProfileFiles
      // {
        ".docker/cli-plugins/docker-buildx" = {
          source = "${pkgs.docker-buildx}/bin/docker-buildx";
          force = true;
        };
        ".local/share/qwen3-asr/Qwen3-ASR-0.6B" = {
          source = qwen3AsrModel;
          force = true;
        };
      };

    activation = {
      npmPrefix = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        /bin/mkdir -p "${homeDir}/.local/bin" "${homeDir}/.local/lib/node_modules"
      '';

      # Seed the canonical shared-config tree the per-profile symlinks point
      # at, so the links are never dangling on a fresh machine. Pre-profile
      # content displaced to *.hm-backup by the symlink pass becomes the
      # seed, instead of an empty skeleton silently replacing it.
      claudeSharedSkeleton = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        /bin/mkdir -p ${lib.concatMapStringsSep " " (dir: ''"${claudeSharedDir}/${dir}"'') claudeSharedDirs}
        for item in ${lib.concatStringsSep " " claudeSharedDirs}; do
          backup="${claudeProfileDirs.main}/$item.hm-backup"
          shared="${claudeSharedDir}/$item"
          if [ -d "$backup" ] && [ -z "$(/bin/ls -A "$shared")" ]; then
            /bin/cp -R "$backup/." "$shared/"
          fi
        done
      '';

      # Re-assert the account-agnostic settings into each profile's writable
      # settings.json: /config edits to keys outside claudeSharedSettings
      # survive; keys inside it revert on the next switch. The .last file
      # tracks what was asserted so deleted shared keys get removed too.
      claudeSettingsMerge = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        for dir in ${lib.concatMapStringsSep " " (dir: ''"${dir}"'') (lib.attrValues claudeProfileDirs)}; do
          /bin/mkdir -p "$dir"
          target="$dir/settings.json"
          # -s, not -e: an empty file would fail the merge rather than seed it.
          [ -s "$target" ] || echo '{}' > "$target"

          # A corrupt profile file must not brick every later activation:
          # quarantine and reseed instead of aborting.
          if ! ${pkgs.jq}/bin/jq -e 'type == "object"' "$target" > /dev/null 2>&1; then
            echo "Quarantining unparseable $target to $target.corrupt" >&2
            /bin/mv "$target" "$target.corrupt"
            echo '{}' > "$target"
          fi

          applied="$dir/.claude-shared-settings.last"
          [ -s "$applied" ] || echo '{}' > "$applied"

          tmp="$target.hm-merge"
          if ${pkgs.jq}/bin/jq -s \
            'def leaves: if type == "object" then keys[] as $k | [$k] + (.[$k] | leaves) else [] end;
             ([.[1] | leaves] - [.[2] | leaves]) as $stale
             | (.[0] | delpaths($stale)) * .[2]' \
            "$target" "$applied" "${claudeSharedSettingsFile}" > "$tmp"; then
            # Skip the rewrite when the merge is a no-op, so a routine switch
            # doesn't churn the mtime of a file a running Claude Code watches.
            if /usr/bin/cmp -s "$tmp" "$target"; then
              /bin/rm -f "$tmp"
            else
              /bin/mv "$tmp" "$target"
            fi
            /bin/cp "${claudeSharedSettingsFile}" "$applied"
          else
            /bin/rm -f "$tmp"
            echo "Failed to merge shared Claude settings into $target" >&2
            exit 1
          fi
        done
      '';

      # Codex rewrites config.toml itself, so set its bell keys in place.
      codexBell = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        target="${homeDir}/.codex/config.toml"
        tmp="$target.hm-bell"
        /bin/mkdir -p "${homeDir}/.codex"
        [ -e "$target" ] || /usr/bin/install -m 600 /dev/null "$target"
        set_codex() {
          # An unparseable file must not abort the rest of activation.
          if ${pkgs.toml-cli}/bin/toml set "$target" "$1" "$2" > "$tmp"; then
            /usr/bin/cmp -s "$tmp" "$target" || /bin/cat "$tmp" > "$target"
          else
            echo "Skipping $1: could not parse $target" >&2
          fi
          /bin/rm -f "$tmp"
        }
        set_codex tui.notification_method bel
        set_codex tui.notification_condition always
      '';

      # roborev rewrites config.toml (replacing any symlink), so set chosen keys in place.
      roborevConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        target="${homeDir}/.roborev/config.toml"
        /bin/mkdir -p "${homeDir}/.roborev"
        [ -e "$target" ] || /usr/bin/install -m 600 /dev/null "$target"
        # mktemp files are 0600; the live file is swapped in one rename.
        staged=$(/usr/bin/mktemp "$target.hm-config.XXXXXX")
        next=$(/usr/bin/mktemp "$target.hm-config.XXXXXX")
        /bin/cat "$target" > "$staged"
        set_roborev() {
          ${pkgs.toml-cli}/bin/toml set "$staged" "$1" "$2" > "$next" \
            && /bin/cat "$next" > "$staged"
        }
        if set_roborev default_agent codex \
          && set_roborev claude_code_cmd claude-alt \
          && set_roborev review_min_severity medium; then
          /usr/bin/cmp -s "$staged" "$target" || /bin/mv "$staged" "$target"
        else
          echo "Skipping roborev config: could not parse $target" >&2
        fi
        /bin/rm -f "$staged" "$next"
      '';

      # Keep existing per-path choices (including re-enables) and add only
      # matching installed skills. Synced bundles and plugin files stay intact.
      codexSkillExclusions = lib.hm.dag.entryAfter [ "codexBell" "claudeSharedSkeleton" ] ''
        run ${codexSkillsPython}/bin/python ${../../config/agents/merge-codex-skills.py} \
          "${homeDir}/.codex/config.toml" "${claudeSharedDir}/skills" \
          ${../../config/agents/codex-skill-exclusions.json}
      '';
    };
  };

  services = {
    ollama = {
      enable = true;
      environmentVariables = {
        # Muse Glimmer's full window; ~12 GiB of q8_0 KV at 128k fits easily
        # in 128 GiB. Keep this aligned with OpenCode's model limit.
        OLLAMA_CONTEXT_LENGTH = "131072";
        OLLAMA_FLASH_ATTENTION = "1";
        # The launch agent stays alive; unload only the model after it has been
        # idle so the next request gets a fresh Metal-aware load.
        OLLAMA_KEEP_ALIVE = "30m";
        OLLAMA_KV_CACHE_TYPE = "q8_0";
      };
    };

    syncthing = {
      enable = true;
      overrideDevices = false;
      overrideFolders = false;
      # Home-network only: LAN discovery, no global discovery, relays or UPnP
      # port opening. No phoning home and no self-upgrade of the Nix binary.
      settings.options = {
        globalAnnounceEnabled = false;
        relaysEnabled = false;
        natEnabled = false;
        urAccepted = -1;
        crashReportingEnabled = false;
        autoUpgradeIntervalH = 0;
      };
    };
  };

  programs = {
    ssh = {
      enable = true;
      # No implicit Host * defaults from the module; everything is explicit.
      enableDefaultConfig = false;
      includes = [
        "${homeDir}/.colima/ssh_config"
        # Machine-local hosts that shouldn't be versioned (ephemeral
        # engagement/bastion entries); a glob so nothing breaks when empty.
        "${homeDir}/.ssh/config.d/*"
      ];
      settings."*" = {
        User = "root";
        # Load keys into the agent lazily on first use, instead of ssh-add
        # at shell startup. No IdentityFile: ssh tries its default identity
        # list, so keys aren't pinned by name here.
        AddKeysToAgent = "yes";
        # Post-quantum hybrids first, 256-bit curves last. Set here because
        # Apple's /etc/ssh/crypto.conf otherwise puts ecdh-sha2-nistp256 first.
        # Only names Apple's ssh knows: an unknown one is a config error.
        KexAlgorithms = lib.concatStringsSep "," [
          "mlkem768x25519-sha256"
          "sntrup761x25519-sha512"
          "sntrup761x25519-sha512@openssh.com"
          "ecdh-sha2-nistp384"
          "ecdh-sha2-nistp521"
          "diffie-hellman-group16-sha512"
          "diffie-hellman-group18-sha512"
          "diffie-hellman-group-exchange-sha256"
          "curve25519-sha256"
          "curve25519-sha256@libssh.org"
          "diffie-hellman-group14-sha256"
          "ecdh-sha2-nistp256"
        ];
      };
    };

    zsh = {
      shellAliases = claudeProfileAliases;

      # Every zsh startup, for the same stale-tmux-server reason as common.nix.
      envExtra = ''
        export COLIMA_SAVE_CONFIG=false
      '';

      initContent = lib.mkMerge [
        # After the shared block in common.nix.
        (lib.mkOrder 1100 ''
          # Multi-account Claude Code: each profile is an isolated
          # CLAUDE_CONFIG_DIR, so credentials and session state never cross
          # accounts. Shared config (CLAUDE.md/commands/agents/skills) is
          # symlinked from ~/.claude-shared by home.file. Each profile needs
          # one interactive /login; upstream requires that per profile.
          #
          # `${claudeDefaultProfile}` is deliberately the *absence* of
          # CLAUDE_CONFIG_DIR, not a path to ~/.claude. Claude Code only keeps
          # its account/onboarding state at ~/.claude.json while the variable
          # is unset; exporting it — even to ~/.claude — makes it read
          # $CLAUDE_CONFIG_DIR/.claude.json instead, which has no oauthAccount
          # and re-runs onboarding. The map still records the directory because
          # the settings merge and shared symlinks need it; only ccuse
          # treats the default specially.
          typeset -gA CLAUDE_PROFILES=(${
            lib.concatStringsSep " " (
              lib.mapAttrsToList (profile: dir: "${profile} \"${dir}\"") claudeProfileDirs
            )
          })

          # One launch under a profile; the ccm/cca aliases always pass the
          # profile. Routed through ccuse so the unset-vs-export rule has
          # exactly one owner; the subshell keeps ccuse's environment change
          # local to this launch.
          _claude_launch() {
            (
              ccuse "$1" > /dev/null || exit 1
              shift
              command claude "$@"
            )
          }

          # Pin every later claude in this shell (and tmux pane) to a profile.
          ccuse() {
            local dir="''${CLAUDE_PROFILES[$1]}"
            if [[ -z "$dir" ]]; then
              echo "usage: ccuse <''${(kj:|:)CLAUDE_PROFILES}>" >&2
              return 1
            fi
            if [[ "$1" == ${claudeDefaultProfile} ]]; then
              unset CLAUDE_CONFIG_DIR
            else
              export CLAUDE_CONFIG_DIR="$dir"
            fi
            echo "→ $1"
          }
        '')
        # Last, since attaching blocks the rest of startup.
        (lib.mkAfter ''
          # Anonymous function so `session` doesn't leak into the shell.
          () {
            [[ -z "$TMUX" && -t 0 && -t 1 ]] && (( $+commands[tmux] )) || return 0
            local session
            session=$(tmux list-sessions -F '#{session_name}' -f '#{==:#{session_attached},0}' 2>/dev/null | head -1)
            if [[ -n "$session" ]]; then
              tmux attach -t "$session" || true
            else
              tmux new-session -s "default-$$" || true
            fi
          }
        '')
      ];
    };
  };
}
