{
  config,
  lib,
  ...
}: let
  cfg = config.programs.agentSkills;

  inherit
    (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;

  # External skills are linked through a stable per-skill symlink in this
  # directory, which activation points at the resolved external path.
  externalStateDir = "${config.xdg.stateHome}/agent-skills/external";

  allSkills =
    cfg.skills
    // lib.mapAttrs (
      name: _pattern: config.lib.file.mkOutOfStoreSymlink "${externalStateDir}/${name}"
    )
    cfg.externalSkills;

  mkSkillFiles = targetRoot:
    lib.mapAttrs' (
      name: source:
        lib.nameValuePair "${targetRoot}/${name}" {
          inherit source;
        }
    )
    allSkills;

  enabledTargetFiles = lib.mkMerge [
    (lib.optionalAttrs cfg.targets.generic (mkSkillFiles ".agents/skills"))
    (lib.optionalAttrs cfg.targets.claude (mkSkillFiles ".claude/skills"))
  ];

  invalidSkills =
    lib.filterAttrs (
      _name: source: !(builtins.pathExists "${source}/SKILL.md")
    )
    cfg.skills;

  invalidNames =
    lib.filterAttrs (
      name: _source:
        builtins.stringLength name
        > 64
        || builtins.match "^[a-z0-9]+(-[a-z0-9]+)*$" name == null
    )
    (cfg.skills // cfg.externalSkills);

  duplicateNames = lib.attrNames (builtins.intersectAttrs cfg.skills cfg.externalSkills);

  relativeExternalSkills = lib.filterAttrs (_name: pattern: !lib.hasPrefix "/" pattern) cfg.externalSkills;
in {
  options.programs.agentSkills = {
    enable = mkEnableOption "declaratively managed Agent Skills";

    skills = mkOption {
      type = types.attrsOf types.path;
      default = {};
      description = ''
        Agent skill directories to install, indexed by their destination name.
        Every directory must contain a SKILL.md file.
      '';
      example = lib.literalExpression ''
        {
          code-review = inputs.agent-skills.skills.code-review;
          local-project = ./skills/local-project;
        }
      '';
    };

    externalSkills = mkOption {
      type = types.attrsOf types.str;
      default = {};
      description = ''
        Agent skill directories outside the Nix store, such as skills shipped by
        a Homebrew cask, indexed by their destination name. Each value is an
        absolute path that may contain shell glob patterns, for example for a
        version directory. Activation links the skill to the highest matching
        version and warns when nothing matches or the match has no SKILL.md.
      '';
      example = lib.literalExpression ''
        {
          terminal-browser = "/opt/homebrew/Caskroom/terminal-browser/*/terminal-browser/skills/default/terminal-browser";
        }
      '';
    };

    targets = {
      generic = mkOption {
        type = types.bool;
        default = true;
        description = "Install skills into ~/.agents/skills.";
      };

      claude = mkOption {
        type = types.bool;
        default = false;
        description = "Install skills into ~/.claude/skills.";
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = invalidSkills == {};
        message = ''
          programs.agentSkills.skills contains directories without SKILL.md: ${
            lib.concatStringsSep ", " (lib.attrNames invalidSkills)
          }
        '';
      }
      {
        assertion = invalidNames == {};
        message = ''
          programs.agentSkills.skills has invalid names: ${
            lib.concatStringsSep ", " (lib.attrNames invalidNames)
          }. Names must be at most 64 characters and contain only lowercase
          letters, numbers, and single hyphens.
        '';
      }
      {
        assertion = duplicateNames == [];
        message = ''
          programs.agentSkills.skills and programs.agentSkills.externalSkills
          both define: ${lib.concatStringsSep ", " duplicateNames}
        '';
      }
      {
        assertion = relativeExternalSkills == {};
        message = ''
          programs.agentSkills.externalSkills needs absolute paths: ${
            lib.concatStringsSep ", " (lib.attrNames relativeExternalSkills)
          }
        '';
      }
    ];

    home.file = enabledTargetFiles;

    home.activation.agentSkillsExternal = lib.mkIf (cfg.externalSkills != {}) (
      lib.hm.dag.entryAfter ["writeBoundary"] ''
        agentSkillsLinkExternal() {
          local name="$1" pattern="$2" IFS=$'\n' target
          local -a matches
          shopt -s nullglob
          # Expand the glob without splitting the path on spaces.
          matches=($pattern)
          shopt -u nullglob
          if (( ''${#matches[@]} == 0 )); then
            warnEcho "Agent skill $name: nothing matches $pattern"
            return
          fi
          target=$(printf '%s\n' "''${matches[@]}" | sort -V | tail -n 1)
          if [[ ! -f "$target/SKILL.md" ]]; then
            warnEcho "Agent skill $name: $target has no SKILL.md"
            return
          fi
          run ln -s $VERBOSE_ARG "$target" ${lib.escapeShellArg externalStateDir}/"$name"
        }

        run rm -rf ${lib.escapeShellArg externalStateDir}
        run mkdir -p ${lib.escapeShellArg externalStateDir}
        ${lib.concatStringsSep "\n" (lib.mapAttrsToList (
            name: pattern: "agentSkillsLinkExternal ${lib.escapeShellArg name} ${lib.escapeShellArg pattern}"
          )
          cfg.externalSkills)}
      ''
    );
  };
}
