#compdef agent
# agent.nix substitutes the Claude profile names and the orgs root.

_agent_orgs() {
  local -a orgs
  orgs=(~/@ORGS_SUBDIR@/*(N/:t))
  _describe -t orgs org orgs
}

_agent() {
  local -a subcommands profiles
  profiles=(@PROFILES@)
  subcommands=(
    'fleet:shared container for a trusted org'
    'audit:isolated container, in its own VM, for an untrusted repo'
    'doctor:check the VM, host and signing setup'
    'help:show usage and examples'
  )
  if ((CURRENT == 2)); then
    _describe -t commands command subcommands
    return
  fi

  local subcommand="$words[2]"
  shift words
  ((CURRENT--))
  case "$subcommand" in
    help) _values 'command' fleet audit doctor ;;
    fleet)
      _arguments \
        '--rebuild[rebuild the container first]' \
        '(-p --profile)--alt[use the alt Claude profile]' \
        '(--alt -p --profile)'{-p,--profile}"[Claude profile]:profile:($profiles)" \
        '1:org:_agent_orgs' \
        '*::command:_normal'
      ;;
    audit) _arguments '1:repository:_files -/' '*::command:_normal' ;;
  esac
}

_agent "$@"
