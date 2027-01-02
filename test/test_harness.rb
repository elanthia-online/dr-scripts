require 'ostruct'

module Harness
  # Lich global for the last time a user sent a command to the game
  $_IDLETIMESTAMP_ = Time.now
  # Lich global for the last time a script sent a command to the game
  $_SCRIPTIDLETIMESTAMP_ = Time.now
  # Indicate to scripts that we are in test mode
  $_TEST_MODE_ = true

  # Lich core constant mapping long direction names to their short forms
  # (mirrors lich/constants.rb). Scripts index it as SHORTDIR['north'] => 'n'.
  SHORTDIR = {
    'out'       => 'out',
    'northeast' => 'ne',
    'southeast' => 'se',
    'southwest' => 'sw',
    'northwest' => 'nw',
    'up'        => 'up',
    'down'      => 'down',
    'north'     => 'n',
    'east'      => 'e',
    'south'     => 's',
    'west'      => 'w',
  }.freeze

  # Lich global list of ordinal words used to disambiguate duplicate items/npcs
  # (e.g. "second guard"). Some specs re-assign this at load; harmless for a global.
  $ORDINALS = %w[first second third fourth fifth sixth seventh eighth ninth tenth].freeze

  class DRSpells
    @@_data_store = {}

    def self._reset
      @@_data_store = {}
    end

    def self._set_active_spells(val)
      @@_data_store['active_spells'] = val
    end

    def self.active_spells
      @@_data_store['active_spells'] || {}
    end

    def self._set_known_spells(val)
      @@_data_store['known_spells'] = val
    end

    def self.known_spells
      @@_data_store['known_spells'] || {}
    end
  end

  class DRStats
    @@_data_store = {}

    def self._reset
      @@_data_store = {}
    end

    def self.race
      @@_data_store['race']
    end

    def self.race=(val)
      @@_data_store['race'] = val
    end

    def self.guild
      @@_data_store['guild']
    end

    def self.guild=(val)
      @@_data_store['guild'] = val
    end

    def self.gender
      @@_data_store['gender']
    end

    def self.gender=(val)
      @@_data_store['gender'] = val
    end

    def self.age
      @@_data_store['age']
    end

    def self.age=(val)
      @@_data_store['age'] = val
    end

    def self.circle
      @@_data_store['circle']
    end

    def self.circle=(val)
      @@_data_store['circle'] = val
    end

    def self.strength
      @@_data_store['strength']
    end

    def self.strength=(val)
      @@_data_store['strength'] = val
    end

    def self.stamina
      @@_data_store['stamina']
    end

    def self.stamina=(val)
      @@_data_store['stamina'] = val
    end

    def self.reflex
      @@_data_store['reflex']
    end

    def self.reflex=(val)
      @@_data_store['reflex'] = val
    end

    def self.agility
      @@_data_store['agility']
    end

    def self.agility=(val)
      @@_data_store['agility'] = val
    end

    def self.intelligence
      @@_data_store['intelligence']
    end

    def self.intelligence=(val)
      @@_data_store['intelligence'] = val
    end

    def self.wisdom
      @@_data_store['wisdom']
    end

    def self.wisdom=(val)
      @@_data_store['wisdom'] = val
    end

    def self.discipline
      @@_data_store['discipline']
    end

    def self.discipline=(val)
      @@_data_store['discipline'] = val
    end

    def self.charisma
      @@_data_store['charisma']
    end

    def self.charisma=(val)
      @@_data_store['charisma'] = val
    end

    def self.concentration
      @@_data_store['concentration']
    end

    def self.concentration=(val)
      @@_data_store['concentration'] = val
    end

    def self.favors
      @@_data_store['favors']
    end

    def self.favors=(val)
      @@_data_store['favors'] = val
    end

    def self.tdps
      @@_data_store['tdps']
    end

    def self.tdps=(val)
      @@_data_store['tdps'] = val
    end

    def self.balance
      @@_data_store['balance']
    end

    def self.balance=(val)
      @@_data_store['balance'] = val
    end

    def self.encumbrance
      @@_data_store['encumbrance']
    end

    def self.encumbrance=(val)
      @@_data_store['encumbrance'] = val
    end

    def self.health
      @@_data_store['health']
    end

    def self.health=(val)
      @@_data_store['health'] = val
    end

    def self.mana
      @@_data_store['mana']
    end

    def self.mana=(val)
      @@_data_store['mana'] = val
    end

    def self.native_mana
      case DRStats.guild
      when 'Necromancer'
        'arcane'
      when 'Barbarian', 'Thief'
        nil
      when 'Moon Mage', 'Trader'
        'lunar'
      when 'Warrior Mage', 'Bard'
        'elemental'
      when 'Cleric', 'Paladin'
        'holy'
      when 'Empath', 'Ranger'
        'life'
      end
    end

    def self.fatigue
      @@_data_store['fatigue']
    end

    def self.fatigue=(val)
      @@_data_store['fatigue'] = val
    end

    def self.spirit
      @@_data_store['spirit']
    end

    def self.spirit=(val)
      @@_data_store['spirit'] = val
    end

    def self.barbarian?
      DRStats.guild == 'Barbarian'
    end

    def self.bard?
      DRStats.guild == 'Bard'
    end

    def self.cleric?
      DRStats.guild == 'Cleric'
    end

    def self.commoner?
      DRStats.guild == 'Commoner'
    end

    def self.empath?
      DRStats.guild == 'Empath'
    end

    def self.moon_mage?
      DRStats.guild == 'Moon Mage'
    end

    def self.necromancer?
      DRStats.guild == 'Necromancer'
    end

    def self.paladin?
      DRStats.guild == 'Paladin'
    end

    def self.ranger?
      DRStats.guild == 'Ranger'
    end

    def self.thief?
      DRStats.guild == 'Thief'
    end

    def self.trader?
      DRStats.guild == 'Trader'
    end

    def self.warrior_mage?
      DRStats.guild == 'Warrior Mage'
    end
  end

  # Lich's DRInfomon, for scripts that wait on its login commands. The double
  # reports startup as finished, as it is for every script started after
  # login; an example about a script that starts during login sets it false
  # with _set_startup_complete.
  class DRInfomon
    @@startup_complete = true

    def self._reset
      @@startup_complete = true
    end

    # @param val [Boolean] what startup_complete? answers until the next reset
    def self._set_startup_complete(val)
      @@startup_complete = val
    end

    # @return [Boolean] whether the info/played/exp/ability commands DRInfomon
    #   sends at login have all finished
    def self.startup_complete?
      @@startup_complete
    end
  end

  class DRSkill
    @@_data_store = {}
    @@_xp_store = {}
    @@_modrank_store = {}
    @@_gained_skills = []

    def self._reset
      @@_data_store = {}
      @@_xp_store = {}
      @@_modrank_store = {}
      @@_gained_skills = []
    end

    # Lich's DRSkill.gained_skills: the { skill:, change: } entries recorded
    # while UserVars.echo_exp is on. Callers clear it in place.
    def self.gained_skills
      @@_gained_skills
    end

    def self._set_rank(skillname, val)
      @@_data_store[skillname] = val
    end

    def self.getrank(skillname)
      @@_data_store[skillname] || 100
    end

    def self._set_xp(skillname, val)
      @@_xp_store[skillname] = val
    end

    def self._reset_xp
      @@_xp_store = {}
    end

    def self.getxp(skillname)
      @@_xp_store[skillname] || 0
    end

    def self._set_modrank(skillname, val)
      @@_modrank_store[skillname] = val
    end

    def self._reset_modrank
      @@_modrank_store = {}
    end

    def self.getmodrank(skillname)
      @@_modrank_store[skillname] || 0
    end
  end

  class DRRoom
    @@_data_store = {}

    def self._reset
      @@_data_store = {}
    end

    def self.npcs
      @@_data_store['npcs'] || []
    end

    def self.npcs=(val)
      @@_data_store['npcs'] = val
    end

    def self.pcs
      @@_data_store['pcs'] || []
    end

    def self.pcs=(val)
      @@_data_store['pcs'] = val
    end

    def self.exits
      @@_data_store['exits'] || []
    end

    def self.exits=(val)
      @@_data_store['exits'] = val
    end

    def self.title
      @@_data_store['title'] || ''
    end

    def self.title=(val)
      @@_data_store['title'] = val
    end

    def self.description
      @@_data_store['description'] || ''
    end

    def self.description=(val)
      @@_data_store['description'] = val
    end

    def self.group_members
      @@_data_store['group_members'] || []
    end

    def self.group_members=(val)
      @@_data_store['group_members'] = val
    end

    def self.pcs_prone
      @@_data_store['pcs_prone'] || []
    end

    def self.pcs_prone=(val)
      @@_data_store['pcs_prone'] = val
    end

    def self.pcs_sitting
      @@_data_store['pcs_sitting'] || []
    end

    def self.pcs_sitting=(val)
      @@_data_store['pcs_sitting'] = val
    end

    def self.dead_npcs
      @@_data_store['dead_npcs'] || []
    end

    def self.dead_npcs=(val)
      @@_data_store['dead_npcs'] = val
    end

    # Noun rule only: npcs minus every NPC whose noun equals an entry. The
    # real lich-5 method (#1817) also drops the creatures an entry names by
    # full name or a multi-word phrase; a spec that needs that should
    # `allow(DRRoom).to receive(:unignored_npcs).and_return(...)`.
    def self.unignored_npcs(ignored)
      npcs - Array(ignored).compact.map(&:to_s)
    end

    def self.room_objs
      @@_data_store['room_objs'] || []
    end

    def self.room_objs=(val)
      @@_data_store['room_objs'] = val
    end
  end

  # The hands as GameObj shows them: name and noun are the held item's
  # name ('Empty' when nothing is held), and id is the game's id of the
  # held item, looked up by that name in $hand_ids (nil when $hand_ids has
  # no id for it, as for an empty hand). A spec gives held items ids by
  # setting $hand_ids, `{ full item name => id }`, or through
  # ReplayCommons.new(ids:). Two items of one name (two stacks of one
  # remedy) need ids of their own: $hand_item_ids, `{ right: [name, id],
  # left: [name, id] }`, gives the id of what each hand holds and wins over
  # $hand_ids while the hand still holds that name (a spec that sets
  # $right_hand itself is not shown a stale id).
  class GameObj
    # @return [OpenStruct] the left hand's name, noun and id
    def self.left_hand
      item = Harness.left_hand || 'Empty'
      OpenStruct.new({ name: item, noun: hand_noun(item), id: hand_id(:left, Harness.left_hand) })
    end

    # The id GameObj shows for what a hand holds: its own id from
    # $hand_item_ids when that hand still holds the name it was given for,
    # else the id of its name in $hand_ids.
    #
    # @param hand [Symbol] :right or :left
    # @param name [String, nil] the held item's name
    # @return [String, nil]
    def self.hand_id(hand, name)
      own_name, own_id = ($hand_item_ids || {})[hand]
      return own_id if own_id && !name.nil? && own_name == name

      ($hand_ids || {})[name]
    end

    # The noun GameObj shows for what a hand holds: the game's own noun,
    # which a spec gives through $hand_nouns, `{ name => noun }`; else
    # the noun lich-5's DRC.get_noun takes from the name.
    #
    # @param name [String] the held item's name
    # @return [String, nil]
    def self.hand_noun(name)
      ($hand_nouns || {})[name] || Harness._noun(name)
    end

    def self.left_hand=(val)
      Harness.left_hand(val)
    end

    # @return [OpenStruct] the right hand's name, noun and id
    def self.right_hand
      item = Harness.right_hand || 'Empty'
      OpenStruct.new({ name: item, noun: hand_noun(item), id: hand_id(:right, Harness.right_hand) })
    end

    def self.right_hand=(val)
      Harness.right_hand(val)
    end

    # @return [Array<OpenStruct>, nil] the room's NPCs, as GameObj.npcs lists
    #   them (name, noun, id); nil, as in lich-5 (registry_or_nil), when the
    #   room has none. Specs set $room_npcs; reset_data empties it.
    def self.npcs
      $room_npcs.nil? || $room_npcs.empty? ? nil : $room_npcs
    end

    # @return [Array<OpenStruct>, nil] the worn items, as GameObj.inv lists
    #   them (name, noun, id); nil, as in lich-5, before any were streamed.
    #   Specs set $worn_items; reset_data empties it.
    def self.inv
      $worn_items
    end

    # @return [Hash{String => Array<OpenStruct>}] container id => the
    #   contents GameObj knows; specs set $containers, reset_data empties it
    def self.containers
      $containers || {}
    end

    # @return [Array<OpenStruct>, nil] the room's objects as GameObj.loot
    #   lists them (name, noun, id, from the links in the room's object
    #   list, in the order listed); empty when the room objects come without
    #   links. Specs set $room_loot; reset_data empties it.
    def self.loot
      $room_loot
    end

    # @return [Array<OpenStruct>] the objects named in the room description
    #   (lich-5 GameObj.room_desc). Specs set $room_desc; reset_data empties it.
    def self.room_desc
      $room_desc
    end
  end

  class Flags
    @@flags = {}
    @@matchers = {}

    def self._reset
      @@flags = {}
      @@matchers = {}
    end

    def self.[](key)
      @@flags[key]
    end

    def self.[]=(key, value)
      @@flags[key] = value
    end

    def self.add(key, *matchers)
      @@flags[key] = false
      @@matchers[key] = matchers.map { |item| item.is_a?(Regexp) ? item : /#{item}/i }
    end

    def self.reset(key)
      @@flags[key] = false
    end

    def self.delete(key)
      @@matchers.delete key
      @@flags.delete key
    end

    def self.flags
      @@flags
    end

    def self.matchers
      @@matchers
    end
  end

  # Game lines for specs, delivered the way lich-5 hands them on, and DRC.bput
  # answered the way lich-5 picks its reply. Include it in a describe block:
  #
  #   describe 'the target pattern' do
  #     include GameLineFeed
  #
  #     it 'sees the pattern form' do
  #       deliver('Your formation of a targeting pattern around <pushBold/>a ' \
  #               '<a exist="35473865" noun="moradu">jeol moradu</a><popBold/> has completed.')
  #     end
  #   end
  #
  # The line models live in ReplayGame (test/replay_game.rb), which cites the
  # lich-5 code each one follows; this module only applies them.
  module GameLineFeed
    # One server line arrives. Flags see it first, with object links removed
    # and doubled bold collapsed (ReplayGame.match_line, as DRParser.parse
    # does before any hook runs); then the DownstreamHooks get it as sent,
    # links and all. A hook that drops the line does not hide it from Flags.
    #
    # @param line [String] the line as the game sends it, XML included
    # @return [void]
    # @example
    #   Flags.add('pattern-formed', /pattern around <pushBold\/>a jeol moradu/)
    #   deliver('Your formation of a targeting pattern around <pushBold/>a ' \
    #           '<a exist="35473865" noun="moradu">jeol moradu</a><popBold/> has completed.')
    #   Flags['pattern-formed'][0] # => "pattern around <pushBold/>a jeol moradu"
    def deliver(line)
      ReplayGame.check_events(ReplayGame.match_line(line))
      DownstreamHook.run(line)
      nil
    end

    # What DRC.bput returns when the game sends +lines+ after the command: the
    # first line, in arrival order, that any pattern matches gives that
    # pattern's matched text, even when a pattern listed earlier matches a
    # later line. String patterns match case-insensitively, as lich-5 makes
    # them /pattern/i. A leading options Hash is dropped, as bput drops it;
    # a Hash anywhere else is made a pattern, as bput makes it one.
    #
    # @note Lines are matched as given: bput's XML stripping is not modelled,
    #   so pass the text a script reads.
    # @note bput's resend lines are not modelled: a line bput waits out and
    #   answers by sending the command again ("You are still stunned", a
    #   "...wait 3 seconds." line, "Sorry, you may only type ahead" and the
    #   rest of its resend cases) is matched here like any other line.
    # @param lines [Array<String>] the lines the game sends, in order
    # @param patterns [Array<String, Regexp, Hash, Array>] bput's patterns
    # @return [String] the matched text, or '' when nothing matches
    # @example
    #   game_reply(["You put your coffer in your traveler's pack.", 'Roundtime: 2 sec.'], ['Roundtime', /coffer/])
    #   # => "coffer"
    def game_reply(lines, patterns)
      patterns = patterns.drop(1) if patterns.first.is_a?(Hash)
      regexes = patterns.flatten.map { |p| p.is_a?(Regexp) ? p : /#{p}/i }
      lines.each do |line|
        regexes.each do |regex|
          match = line.match(regex)
          return match[0] if match
        end
      end
      ''
    end

    # Stubs DRC.bput so every command gets the same +lines+ back, picked as
    # {#game_reply} picks them. The lines are not delivered to Flags.
    #
    # @param lines [Array<String>] the lines the game sends after each command
    # @return [Array<String>] the commands sent, in order; filled as the
    #   example runs
    # @example
    #   sent = bput_replying('...the orb is not yet fully prepared.')
    #   # ... run the code ...
    #   expect(sent).to eq(['rub my Kuniyo orb'])
    def bput_replying(*lines)
      sent = []
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        game_reply(lines, patterns)
      end
      sent
    end

    # Stubs DRC.bput so each command gets the lines +replies+ lists for that
    # exact command, picked as {#game_reply} picks them. A command not listed
    # gets no line back, so bput returns '' as it does on a timeout. The
    # lines are not delivered to Flags.
    #
    # @param replies [Hash{String => Array<String>}] command => the lines the
    #   game sends after it
    # @return [Array<String>] the commands sent, in order; filled as the
    #   example runs
    # @example
    #   sent = bput_replying_to('tap Hodierna orb' => ['I could not find what you were referring to.'])
    #   # ... run the code ...
    #   expect(sent).to eq(['tap Hodierna orb'])
    def bput_replying_to(replies)
      sent = []
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        game_reply(replies.fetch(command, []), patterns)
      end
      sent
    end

    # Stubs DRC.bput as {#bput_replying_to} does, but keeps each command with
    # everything it was sent with: the options Hash (when given) and the
    # patterns, as bput received them. Raises once 40 commands have gone out,
    # so a retry that never stops fails fast.
    #
    # @param replies [Hash{String => Array<String>}] command => the lines the
    #   game sends after it; a command not listed gets no line back ('')
    # @return [Array<Array(String, Array)>] [command, arguments after it] per
    #   send, in order; filled as the example runs
    # @example
    #   calls = bput_calls('stalk #444' => ['You move into position'])
    #   # ... run the code ...
    #   _command, args = calls.first
    #   args.first # => { 'timeout' => 3 }
    def bput_calls(replies = {})
      calls = []
      allow(DRC).to receive(:bput) do |command, *patterns|
        calls << [command, patterns]
        raise "runaway: #{calls.size} commands sent" if calls.size >= 40

        game_reply(replies.fetch(command, []), patterns)
      end
      calls
    end
  end

  class Script
    def gets?
      get?
    end

    def gets
      get?
    end

    def self.running?(script_name)
      $running_scripts.include?(script_name)
    end

    # Lich's Script.paused?: true for a running script that is paused; nil
    # when it is not running. Specs list paused scripts in $paused_scripts.
    def self.paused?(script_name)
      return nil unless $running_scripts.include?(script_name)

      $paused_scripts.include?(script_name)
    end

    def self.current
      OpenStruct.new(name: 'test-script')
    end

    def self.exists?(_name)
      false
    end

    # Lich's Script.start_child starts a script as the current script's
    # child and returns it (nil when it does not start). Inert here: nothing
    # starts; specs that run one stub it.
    def self.start_child(*_args)
      nil
    end

    def self.at_exit(&_block); end
  end

  # Copied from lich.rbw
  class UpstreamHook
    @@upstream_hooks ||= Hash.new

    def UpstreamHook.add(name, action)
      unless action.class == Proc
        echo "UpstreamHook: not a Proc (#{action})"
        return false
      end
      @@upstream_hooks[name] = action
    end

    def UpstreamHook.run(client_string)
      for key in @@upstream_hooks.keys
        begin
          client_string = @@upstream_hooks[key].call(client_string)
        rescue
          @@upstream_hooks.delete(key)
          respond "--- Lich: UpstreamHook: #{$!}"
          respond $!.backtrace.first
        end
        return nil if client_string.nil?
      end
      return client_string
    end

    def UpstreamHook.remove(name)
      @@upstream_hooks.delete(name)
    end

    def UpstreamHook.list
      @@upstream_hooks.keys.dup
    end
  end

  # Mirrors lich-5's DownstreamHook (lib/common/downstreamhook.rb plus the
  # shared lib/common/hook_registry.rb, adebeef0): add takes persist: and
  # priority:, and run calls hooks in descending priority, equal priorities in
  # registration order (a re-added name keeps its first position). The default
  # priority of zero keeps the historical registration order, so two-argument
  # callers see no change. persist: is recorded (_hook_persist) but there is no
  # script death in the harness, so nothing acts on it. Thread locking and
  # source/owner bookkeeping are left out: specs run one thread.
  class DownstreamHook
    @@downstream_hooks ||= Hash.new
    @@downstream_hook_persist ||= Hash.new
    @@downstream_hook_priorities ||= Hash.new

    # Registers +action+ under +name+, replacing any hook of that name.
    #
    # @param name [String] hook name; one hook per name
    # @param action [Proc] called with a copy of each server line; its return
    #   value is passed to the next hook, and nil drops the line
    # @param persist [Boolean, nil] lifetime relative to the registering script
    #   (true keeps it, false scopes it to the script, nil leaves it undeclared)
    # @param priority [Numeric] finite real; higher values run first
    # @return [Proc, false] the stored proc, or false (with an echo) when
    #   +action+ is not a Proc or +priority+ is not a finite real Numeric
    # @example A hook that must see the line after every default-priority hook
    #   DownstreamHook.add('late', proc { |line| line }, persist: false, priority: -100)
    def DownstreamHook.add(name, action, persist: nil, priority: 0)
      unless action.is_a?(Proc)
        echo "DownstreamHook: not a Proc (#{action})"
        return false
      end
      unless priority.is_a?(Numeric) && priority.real? &&
             (!priority.respond_to?(:finite?) || priority.finite?)
        echo "DownstreamHook: priority must be a finite real Numeric (#{priority.inspect})"
        return false
      end
      @@downstream_hook_persist[name] = persist
      @@downstream_hook_priorities[name] = priority
      @@downstream_hooks[name] = action
    end

    # Passes +server_string+ through every hook in {ordered_hook_names} order.
    # A hook that raises is removed and the line goes on unchanged; a hook
    # removed earlier in the same pass is skipped.
    #
    # @param server_string [String, nil] a server line
    # @return [String, nil] what the hooks pass on; nil when one dropped it
    def DownstreamHook.run(server_string)
      for key in ordered_hook_names
        return nil if server_string.nil?

        begin
          action = @@downstream_hooks[key]
          next unless action

          server_string = action.call(server_string.dup) if server_string.is_a?(String)
        rescue
          remove(key)
          respond "--- Lich: DownstreamHook: #{$!}"
          respond $!.backtrace.first
        end
      end
      return server_string
    end

    # @return [Array<String>] hook names in run order: priority descending,
    #   then registration order
    def DownstreamHook.ordered_hook_names
      @@downstream_hooks.keys.each_with_index
                        .sort_by { |name, index| [-@@downstream_hook_priorities.fetch(name, 0), index] }
                        .map(&:first)
    end

    # @param name [String]
    # @return [Proc, nil] the removed proc, if any
    def DownstreamHook.remove(name)
      @@downstream_hook_persist.delete(name)
      @@downstream_hook_priorities.delete(name)
      @@downstream_hooks.delete(name)
    end

    # @return [Array<String>] a copy of the registered names, in registration order
    def DownstreamHook.list
      @@downstream_hooks.keys.dup
    end

    # @return [Hash{String => Boolean, nil}] the live name -> persist map
    def DownstreamHook._hook_persist
      @@downstream_hook_persist
    end

    # @return [Hash{String => Numeric}] the live name -> priority map
    def DownstreamHook._hook_priorities
      @@downstream_hook_priorities
    end

    # Removes every hook. reset_data calls it before each example, so a hook
    # an earlier example registered and never removed does not run on a later
    # example's lines (GameLineFeed#deliver passes every line through run).
    #
    # @return [void]
    def DownstreamHook._reset
      @@downstream_hooks.clear
      @@downstream_hook_persist.clear
      @@downstream_hook_priorities.clear
      nil
    end
  end

  class EquipmentManager
    def initialize(_settings = nil); end

    def empty_hands; end

    # Gear lookups: nothing is in the gear list unless a spec stubs it.
    def item_by_desc(_description); end

    def get_item?(_item)
      true
    end

    def stow_gear_item(_item, transform_depth: 3) # rubocop:disable Lint/UnusedMethodArgument
      true
    end

    def remove_gear_by; end

    def wear_items(_items); end

    def wear_equipment_set?(_set_name); end
  end

  class Room
    def self.current
      Map.new(
        :id    => 1,
        :wayto => {
          2 => nil
        }
      )
    end
  end

  class Map
    @@_data_store = {}

    def initialize(id: nil, wayto: nil)
      self.id = id
      self.wayto = wayto
    end

    def self._reset
      @@_data_store = {}
    end

    # Map rooms (none by default; override with allow(Map).to receive(:list)).
    def self.list
      []
    end

    # Room ids for a game room UID (none by default, as Lich returns for an
    # unknown UID).
    def self.ids_from_uid(_uid)
      []
    end

    def id
      @@_data_store['id']
    end

    def id=(val)
      @@_data_store['id'] = val
    end

    def wayto
      @@_data_store['wayto']
    end

    def wayto=(val)
      @@_data_store['wayto'] = val
    end
  end

  class XMLData
    @@_room_title = nil
    @@_room_exits = []
    @@_game = nil
    @@_server_time = nil
    @@_name = nil
    @@_room_count = 0
    @@_roundtime_end = 0
    @@_room_description = nil
    @@_prepared_spell = 'None'
    @@_stream_features = [:links]

    def self._reset
      @@_room_title = nil
      @@_room_exits = []
      @@_game = nil
      @@_server_time = nil
      @@_name = nil
      @@_room_count = 0
      @@_roundtime_end = 0
      @@_room_description = nil
      @@_prepared_spell = 'None'
      @@_stream_features = [:links]
    end

    # Whether this session's stream has shown a capability (lich-5
    # XMLData.stream_feature?, xmlparser.rb). :links is set once the parser
    # has seen a linked item (<a exist="...">). Defaults to [:links]: since
    # lich-5 5.23.0 every session gets the linked stream unless the front
    # end's own handshake is kept (--keep-fe-string), whose legacy stream
    # sends no links. Override per example, e.g.
    #   allow(XMLData).to receive(:stream_feature?).with(:links).and_return(false)
    #
    # @param feature [Symbol] e.g. :links
    # @return [Boolean]
    def self.stream_feature?(feature)
      @@_stream_features.include?(feature)
    end

    # @param features [Array<Symbol>] the capabilities the stream has shown
    # @return [Array<Symbol>]
    def self.stream_features=(features)
      @@_stream_features = features
    end

    # The spell the game shows as being prepared (lich-5 XMLData.prepared_spell):
    # the text of the game's <spell> tag, which is 'None' when nothing is
    # prepared. lich-5 xmlparser.rb starts it at 'None' too, so it is never nil.
    #
    # @return [String]
    def self.prepared_spell
      @@_prepared_spell
    end

    # @param val [String] the <spell> tag's text
    # @return [String]
    def self.prepared_spell=(val)
      @@_prepared_spell = val
    end

    # The room description text (lich-5 XMLData.room_description). Defaults to nil.
    def self.room_description
      @@_room_description
    end

    def self.room_description=(val)
      @@_room_description = val
    end

    # When the last roundtime the game set ends (lich-5 xmlparser.rb sets it
    # from each <roundTime value='...'/>). Defaults to 0.
    def self.roundtime_end
      @@_roundtime_end
    end

    def self.roundtime_end=(val)
      @@_roundtime_end = val
    end

    # Goes up by one each time the game sends a room, whether or not the map
    # knows it. Defaults to 0.
    def self.room_count
      @@_room_count
    end

    def self.room_count=(val)
      @@_room_count = val
    end

    def self.room_title
      @@_room_title || 'Middle of Nowhere'
    end

    def self.room_title=(val)
      @@_room_title = val
    end

    def self.room_exits
      @@_room_exits
    end

    def self.room_exits=(val)
      @@_room_exits = val
    end

    # DR game instance code (e.g. 'DR' Prime, 'DRX' Platinum, 'DRF' Fallen,
    # 'DRT' Test). Defaults to 'DR' so specs that do not care about the instance
    # see Prime.
    def self.game
      @@_game || 'DR'
    end

    def self.game=(val)
      @@_game = val
    end

    # Game server timestamp used by time/astronomy scripts. Defaults to 0 (an
    # Integer) so arithmetic in the class under test does not blow up when unset.
    def self.server_time
      @@_server_time || 0
    end

    def self.server_time=(val)
      @@_server_time = val
    end

    # Current character name. Defaults to 'TestChar'.
    def self.name
      @@_name || 'TestChar'
    end

    def self.name=(val)
      @@_name = val
    end
  end

  def before_dying(&code)
    Script.at_exit(&code)
  end

  def script
    Script.new
  end

  def smart_pause_all
    []
  end

  def unpause_all_list(scripts)
  end

  def pause_script(*_names); end

  def unpause_script(*_names); end

  def custom_require(*)
    proc { |_args| }
  end

  def pause(duration = 1)
    $pause = duration
    # Don't actually sleep, slows down tests.
    # Use Timecop gem to simulate elapsed time.
    # See test_bput as an example.
    # During a replay (test/replay_game.rb) the pause moves the fake clock.
    $replay_game&.advance(duration)
  end

  # Two modes:
  # - by default it returns $parsed_args as an OpenStruct (plus flex = 'test'),
  #   whatever the definitions say;
  # - with $parse_args_model = true it matches the arguments in $script_vars
  #   (Lich's `variable`) against the definitions the way lich-5's ArgParser
  #   does (test/arg_parser_model.rb), including help + exit on a bad call.
  # reset_data turns the model off and clears $script_vars before each example.
  #
  # @param data [Array<Array<Hash>>] the script's argument forms
  # @param flex_args [Boolean] keep leftover arguments (model only)
  # @return [OpenStruct] the parsed arguments
  # @raise [SystemExit] in model mode, when the arguments match no form or
  #   several, or ask for help
  def parse_args(data, flex_args = false)
    return ArgParserModel.parse(data, variable.drop(1), raw: variable.first.to_s, flex: flex_args) if $parse_args_model

    args = OpenStruct.new($parsed_args.dup || {})
    args.flex = 'test'
    args
  end

  # Lich's display_args (lib/global_defs.rb): prints a script's call format
  # and argument descriptions, as parse_args does on a bad call.
  #
  # @param data [Array<Array<Hash>>] the script's argument forms
  # @return [void]
  def display_args(data)
    ArgParserModel.display_args(data)
  end

  # Mirrors Lich's global variable (Script.current.vars): [0] is the raw
  # argument string, [1..] the arguments as typed, before parse_args downcases
  # them. Specs set $script_vars; reset_data clears it before each example.
  def variable
    $script_vars || []
  end

  def get_settings(dummy = nil)
    $settings_called_with = dummy
    $test_settings
  end

  def get_data(dummy)
    $data_called_with << dummy
    $test_data[dummy.to_sym]
  end

  # Generic per-script configuration store (Lich's UserVars). Different scripts
  # read and write different, script-specific keys (astrology_debug, researcher,
  # smoke_images_known, almanac_last_use, droughtmans_loot_container, ...), so
  # this backs any getter/setter dynamically: an unset key reads back nil,
  # assignment stores the value, and _reset (called by reset_data before every
  # example) clears the store.
  #
  # Override a key for one example with allow(UserVars).to receive(:key)..., or
  # set a value directly with UserVars.key = value. A script that needs a domain
  # default (e.g. combat-trainer's moons) reopens Harness::UserVars to add it.
  class UserVars
    @store = {}

    class << self
      def _store
        @store ||= {}
      end

      def _reset
        @store = {}
      end

      def method_missing(name, *args)
        key = name.to_s
        if key.end_with?('=')
          _store[key.chomp('=').to_sym] = args.first
        else
          _store[name.to_sym]
        end
      end

      def respond_to_missing?(_name, _include_private = false)
        true
      end
    end
  end

  # Mirrors lich-5's SessionVars (lib/sessionvars.rb): an in-memory store shared
  # by the scripts of one session and never saved. Keys are strings, read either
  # as SessionVars[:name] / SessionVars['name'] or SessionVars.name, and storing
  # nil deletes the key, as in lich-5. _reset (called by reset_data before every
  # example) clears it.
  module SessionVars
    @svars = {}

    class << self
      def _reset
        @svars = {}
      end

      def [](name)
        @svars[name.to_s]
      end

      def []=(name, val)
        val.nil? ? @svars.delete(name.to_s) : @svars[name.to_s] = val
      end

      def list
        @svars.dup
      end

      def method_missing(name, *args)
        key = name.to_s
        return self[key] unless key.end_with?('=')

        self[key.chomp('=')] = args.first
      end

      def respond_to_missing?(_name, _include_private = false)
        true
      end
    end
  end

  # After tests run, we need to wipe out/reset
  # constants and other contextual data so that
  # each test doesn't interfere with the others.
  # Not doing so can lead to hard to find bugs
  # because the test framework may run tests
  # in random order, so sometimes things work
  # and then other times they don't.
  # https://stackoverflow.com/questions/11463060/how-to-reload-a-ruby-class
  def reset_data
    $test_data = OpenStruct.new
    $test_settings = OpenStruct.new
    $parsed_args = OpenStruct.new
    # parse_args returns $parsed_args unless an example opts into the
    # ArgParser model; fput and pause go to a replay only while one is set.
    # $script_vars (what the model parses, through `variable`) starts empty,
    # so no example parses the arguments an earlier one left.
    $parse_args_model = false
    $script_vars = nil
    $replay_game = nil

    # We use queues because they are thread safe
    # https://ruby-doc.org/core-2.5.5/Queue.html
    $data_called_with = []
    $warn_msgs = []
    $error_msgs = []
    $history = []
    $server_buffer = []
    $displayed_messages = []
    $running_scripts = []
    $paused_scripts = []

    # Captures for the Lich script seams (respond/start_script/stop_script).
    $respond_messages = []
    $started_scripts = []
    $stopped_scripts = []

    # Overridable character/state flags (default to a safe, inert value).
    $sitting = false
    $stunned = false
    $bleeding = false
    $charname = nil

    # Uses a queue for thread safety.
    # See assert_sends_messages method for usage.
    $sent_messages = Queue.new

    $health = 100
    $spirit = 100
    $concentration = 100
    $dead = false
    $standing = true
    $hidden = false
    $invisible = false

    $left_hand = nil
    $right_hand = nil
    # Held item full name => the game's id GameObj shows for it.
    $hand_ids = {}
    # Held item full name => the game's noun GameObj shows for it.
    $hand_nouns = {}
    # Hand (:right, :left) => [name, id] of the item it holds, for items
    # whose name another item shares (GameObj.hand_id).
    $hand_item_ids = {}
    $worn_items = []
    $room_npcs = []
    $containers = {}
    $room_loot = []
    $room_desc = []

    Flags._reset
    DownstreamHook._reset
    DRSpells._reset
    DRStats._reset
    DRInfomon._reset
    DRSkill._reset
    DRRoom._reset
    Map._reset
    XMLData._reset
    UserVars._reset
    SessionVars._reset
    Lich::DragonRealms::Creature._reset
  end

  def echo(message)
    print(message.to_s + "\n") if $audible
    displayed_messages << message
    if message =~ /^WARNING:/
      $warn_msgs << message
    elsif message =~ /^ERROR:/
      $error_msgs << message
    end
  end

  def message(message = '')
    echo(message)
  end

  def respond(message = '')
    echo(message)
  end

  # Lich's global +debug+ (lich-5 480bdee3 lib/global_defs.rb:446-454, a
  # top-level def, so a private Object method): it yields or echoes only when
  # $LICH_DEBUG is set and returns nil otherwise. A script method that names
  # +debug+ with no local of that name calls this, not a NameError.
  #
  # @param args [Array] what to echo or yield
  # @yield [*args] the debug block, run only when $LICH_DEBUG is set
  # @return [Object, nil] the block's or echo's value, nil when not debugging
  private def debug(*args)
    return unless $LICH_DEBUG

    block_given? ? yield(*args) : echo(*args)
  end

  # Lich's global +checkprep+ (lich-5 lib/global_defs.rb, a top-level def, so
  # a private Object method), same rule: with no argument it answers
  # XMLData.prepared_spell, which is the String 'None' (truthy) when nothing is
  # prepared; with a spell name, whether the prepared spell starts with it.
  #
  # @param spell [String, nil] a spell name to compare, or nil
  # @return [String, Integer, nil, false] the prepared spell's text with no
  #   argument; the match position or nil with a name; false for a non-String
  private def checkprep(spell = nil)
    if spell.nil?
      XMLData.prepared_spell
    elsif !spell.is_a?(String)
      echo('Checkprep error, spell # not implemented!  You must use the spell name')
      false
    else
      XMLData.prepared_spell =~ /^#{spell}/i
    end
  end

  def displayed_messages
    $displayed_messages
  end

  def standing?
    $standing || false
  end

  # Lich's indicator form of standing? (lib/global_defs.rb); both read the same
  # IconSTANDING state, so this follows $standing too.
  def checkstanding
    standing?
  end

  def hiding?
    hidden?
  end

  def hidden?
    $hidden || false
  end

  # Lich's bare form of hidden? (lib/global_defs.rb aliases hiding?, hidden?
  # and hidden to checkhidden), so it follows $hidden too.
  #
  # @return [Boolean] whether the character is hidden
  def hidden
    hidden?
  end

  def invisible?
    $invisible || false
  end

  def dead?
    $dead || false
  end

  def health
    $health || 100
  end

  def spirit
    $spirit || 100
  end

  def concentration
    $concentration || 100
  end

  # Records the command. During a replay (test/replay_game.rb) the replay
  # answers it instead, as Lich's fput would.
  #
  # @param message [String] the command
  # @param waitingfor [Array] fput patterns (a replay models none)
  # @return [Object] the replay's answer (ReplayGame#fput), else the queue
  def fput(message, *waitingfor)
    return $replay_game.fput(message, *waitingfor) if $replay_game

    sent_messages << message
  end

  def put(message)
    sent_messages << message
  end

  def sent_messages
    $sent_messages
  end

  # Raw Lich respond. Captured so specs can assert on script output.
  def _respond(message = '')
    $respond_messages << message
  end

  # Script lifecycle helpers. start_script/stop_script capture their calls so
  # specs can assert which scripts were launched or killed; move/waitfor are
  # inert seams that scripts call during navigation.
  def start_script(name, *args)
    $started_scripts << [name, *args]
  end

  def stop_script(name)
    $stopped_scripts << name
  end

  def move(*_args); end

  def waitfor(*_args); end

  def matchtimeout(_secs, *_args)
    false
  end

  # Character/state seams with test-overridable globals.
  def checkname
    $charname || 'Testchar'
  end

  def sitting?
    $sitting || false
  end

  def stunned?
    $stunned || false
  end

  def bleeding?
    $bleeding || false
  end

  # DragonRealms indicator-based globals (lib/global_defs.rb). Mirror the
  # overridable state flags so specs can drive hidden/invisible/stunned checks.
  def checkstunned
    $stunned || false
  end

  def checkhidden
    $hidden || false
  end

  def checkinvisible
    $invisible || false
  end

  # lich-5 global_defs.rb reads the bleeding indicator; mirrors bleeding?.
  def checkbleeding
    $bleeding || false
  end

  def health=(health)
    $health = health
  end

  def spirit=(spirit)
    $spirit = spirit
  end

  def dead=(dead)
    $dead = dead
  end

  def left_hand=(item)
    $left_hand = item
  end

  def left_hand
    $left_hand
  end

  def right_hand=(item)
    $right_hand = item
  end

  def right_hand
    $right_hand
  end

  def checkleft(*hand)
    return nil if $left_hand.nil?

    hand.flatten!
    hand.empty? ? $left_hand : hand.find { |instance| $left_hand =~ /#{instance}/i }
  end

  def checkright(*hand)
    return nil if $right_hand.nil?

    hand.flatten!
    hand.empty? ? $right_hand : hand.find { |instance| $right_hand =~ /#{instance}/i }
  end

  # lich-5 global_defs.rb aliases these to checkleft/checkright.
  alias lefthand checkleft
  alias righthand checkright

  def waitrt?; end

  # Seconds of roundtime left (lich-5 global_defs.rb); none in the harness.
  # Stub it per example to give a reply a roundtime.
  def checkrt
    0
  end

  def waitcastrt?; end

  def get?
    $history ? $history.shift : nil
  end

  alias get get?

  def reget(*lines)
    lines.flatten!
    history = $server_buffer.dup.join("\n")
    history.gsub!(/<pushStream id=["'](?:spellfront|inv|bounty|society)["'][^>]*\/>.*?<popStream[^>]*>/m, '')
    history.gsub!(/<stream id="Spells">.*?<\/stream>/m, '')
    history.gsub!(/<(compDef|inv|component|right|left|spell|prompt)[^>]*>.*?<\/\1>/m, '')
    history.gsub!(/<[^>]+>/, '')
    history.gsub!('&gt;', '>')
    history.gsub!('&lt;', '<')
    history = history.split("\n").delete_if { |line| line.nil? || line.empty? || line =~ /^[\r\n\s\t]*$/ }
    if lines.first.is_a?(Numeric) || lines.first.to_i.nonzero?
      history = history[-[lines.shift.to_i, history.length].min..-1]
    end
    unless lines.empty? || lines.nil?
      regex = /#{lines.join('|')}/i
      history = history.find_all { |line| line =~ regex }
    end
    if history.empty?
      nil
    else
      history
    end
  end

  def no_pause_all; end

  def no_kill_all; end

  def setpriority(*); end

  # dependency.lic's hometown override, which lich-5 applies to get_settings.
  def shift_hometown(town_name)
    $HOMETOWN = town_name
  end

  def clear_hometown
    $HOMETOWN = nil
  end

  def register_slackbot(username); end

  def send_slackbot_message(message); end

  def clear; end

  def get_character_setting
    $character_setting
  end

  def save_character_profile(data)
    $save_character_profile = data
  end

  def run_script(script)
    thread = Thread.new do
      script = "#{script}.lic" unless script.end_with?('.lic')
      load script
    end
    $threads ||= []
    $threads << thread
    thread
  end

  def run_script_with_proc(scripts, test)
    thread = Thread.new do
      scripts = [scripts] unless scripts.is_a?(Array)
      scripts.each do |script|
        # To collect code coverage with the simplecov gem
        # then the scripts MUST be launched via `require_relative` command.
        # To be launched via `require_relative` command
        # then the scripts MUST use the `.rb` extension.
        script = "tmp/#{script}.rb" unless script.end_with?('.rb')
        require_relative script
      end
      test.call
    end
    $threads ||= []
    $threads << thread
    thread
  end

  # Copied from lich.rbw
  def force_start_script(script_name, cli_vars = [], flags = {})
  end

  def assert_sends_messages(expected_messages)
    expected_messages = expected_messages.clone

    consumer = Thread.new do
      loop do
        message = sent_messages.pop
        if $debug_message_assert
          puts "message  :  #{message}"
          puts "expected :#{expected_messages}"
        end
        expected_messages.delete_at(expected_messages.index(message) || expected_messages.length)
        break if expected_messages.empty?
        sleep 0.1
      end
    end

    10.times do |_|
      sleep 0.1 if consumer.alive?
    end

    $threads.last.kill if $threads

    $debug_message_assert = false
    assert_empty expected_messages, 'Expected script to send messages'
  end

  def assert_displayed_messages_include_any(phrases)
    proc do |_error|
      result = $displayed_messages.any? do |message|
        phrases.any? do |phrase|
          message.include?(phrase)
        end
      end
      assert(result)
    end
  end

  def assert_raise_error(error_class, error_message)
    proc do |error|
      assert_equal(error_class, error.class)
      assert(error.message.include?(error_message))
    end
  end

  # Runs the block with lich-5's NilClass#method_missing in place (v5.27.0
  # lib/common/class_exts/nilclass.rb: nil answers any method it lacks with
  # nil), as scripts see nil in game, then takes it out again. A
  # method_missing NilClass already has, public or private, is left as it is.
  #
  # @yield the code to run under Lich's nil
  # @return [Object] the block's value
  # @example
  #   with_lich_nil_patch { expect(nil.include?('oil')).to be_nil }
  def with_lich_nil_patch
    added = !(NilClass.method_defined?(:method_missing, false) || NilClass.private_method_defined?(:method_missing, false))
    NilClass.class_eval { def method_missing(*_args) = nil } if added
    yield
  ensure
    NilClass.send(:remove_method, :method_missing) if added
  end

  # ---------------------------------------------------------------------------
  # Commons command-module stubs (DRC, DRCI, DRCC, ...).
  #
  # The commons layer cannot be loaded in specs, so these modules provide the
  # union of the methods the scripts call, with neutral defaults (heuristics --
  # a few methods return domain values like DRC.bput -> 'Roundtime'):
  #   - presence / "did it happen" predicates default to false,
  #   - "did the action succeed" checks default to true,
  #   - collection / count accessors default to [] / 0 / {},
  #   - most other methods are an inert nil-returning seam.
  # Individual specs override the handful of returns they assert on with
  # per-example `allow(...).to receive(...)`. Centralizing them here (rather
  # than redefining them in each spec) keeps a single, consistent stub surface
  # so co-running specs cannot clobber each other's game doubles.
  #
  # Add new commons methods here (matching the default conventions above); do
  # not stub them in a single spec. See the "Shared game doubles" section in
  # spec/spec_helper.rb for the full rationale.
  # ---------------------------------------------------------------------------

  # Item long-name decoration/attachment flavor text, copied verbatim from
  # dragonrealms/commons/common.rb so _noun mirrors the real DRC.get_noun.
  FLAVOR_TEXT_PATTERN = /\s?\b(?:(?:colorfully and )?(?:artfully|artistically|attractively|beautifully|bl?ack-|cleverly|clumsily|crudely|deeply|delicately|edged|elaborately|faintly|flamboyantly|front-|fully|gracefully|heavily|held|intricately|lavishly|masterfully|plentifully|prominantly|roughly|securely|sewn|shabbily|shadow-|simply|somberly|skillfully|sloppily|starkly|stitched|tied and|tightly|well-)\s?)?(?:accented|accentuated|acid-etched|adorned|affixed|appliqued|assembled|attached|augmented|awash|backed|back-laced|balanced|banded|batiked|beaded|bearded|bearing|bedazzled|bedecked|bejeweled|beset|bestrewn|blazoned|bordered|bound|braided|branded|brocaded|bristling|brushed|buckled|burned|buttoned|caked|camouflaged|capped|carved|caught|centered|chased|chiseled|cinched|circled|clasped|cloaked|closed|coated|cobbled together|coiled|colored|composed|concealed|connected|constructed|countoured|covered|crafted|crested|crisscrossed|crowded|crowned|cuffed|cut|dangling|dappled|decked|decorated|deformed|depicting|designed|detailed|discolored|displaying|divided|done|dotted|draped|drawn|dressed|drizzled|dusted|edged|elaborately|embedded|embell?ished|emblazed|emblazoned|embossed|embroidered(?: all over| painstakingly)?|enameled(?: across)?|encircled|encrusted|engraved|engulfed|enhanced|entwined|equipped|etched|fashioned(?: so)?|fastened|feathered|featuring|festooned|fettered|filed|filled|firestained|fit|fitted|fixed|flecked|fletched|forged|formed|framed|fringed|frosted|full|gathered|gleaming|glimmering|glittering|goldworked|growing|gypsy-set|hafted|hand-tooled|hanging|heavily(?:-beaded| covered)?|held fast|hemmed|hewn|hideously|highlighted|hilted|honed|hung|impressed|incised|ingeniously repurposed|inscribed|inlaid|inset|interlaced|interspersed|interwoven|jeweled|joined|laced(?: up)?|lacquered|laden|layered|limned|lined|linked|looped|knotted|made|marbled|marked|marred|meshed|mosaicked|mottled|mounted|oiled|oozing|outlined|ornamented|overlai(?:d|n)|padded|painted|paired|patched|pattern-welded|patterned|pinned|plumed|polished|printed|reinforced|reminiscent|rendered|revealing|riddled|ridged|rimed|ringed|riveted|sashed|scarred|scattered|scorched|sculpted|sealed|seamed|secured|securely|set|sewn|shaped|shimmering|shod|shot|shrouded|side-laced|slashed|slung|smeared|smudged|spangled|speckled|spiraled|splatter-dyed|splattered|spotted|sprinkled|stacked|surmounted|surrounded|suspended|stained|stamped|starred|stenciled|stippled|stitched(?: together)?|strapped|streaked|strengthened|strewn|striated|striped|strung|studded|swathed|swirled|tailored|tangled|tapered|tethered|textured|threaded|tied|tightly|tinged|tinted|tipped|tooled|topped|traced|trimmed|twined|veined|vivified|washed|webbed|weighted|whorled|worked|worn|woven|wrapped|wreathed|wrought)?\b ["]?\b(?:a hand-tooled|across|along|an|around|atop|bearing|belted|bright streaks|dangling|designed|detailing|down (?:each leg|one side)|dyed (?:a|and|deep|of|in|night|rust|shimmering|the|to|with)|engravings|entitled|errant pieces|featuring|flaunting|frescoed|from|Gnomish Pride|(?:encased |quartered )?in(?: the)?|into|labeled|leading|like|lining|matching|(?<!stick|slice|chunk|flask|hunk|series|set|pair|piece) of|on|out|overlayed gleaming silver|resembling|shades of color|sporting|surrounding|that|the|through|tinged somber black|titled|to|upon|WAR MONGER|with|within|\b(?:at|bearing|(?:accented |held |secured )?by|carrying|clutching|colored|cradling|dangling|depicting|(?:prominently )?displaying|embossed|etched|featuring|for(?:ming)?|holding|(?<!slice |chunk |flask |hunk |series |set |pair |piece )of|over|patterned|striped|suspending|textured|that)\b \b(?:a (?:band|beaded|brass|cascade|cluster|coral|crown|dead|.+ (?:ingot|boulder|stone|rock|nugget)|fierce|fanged|fringe|glowing|golden|grinning|howling|large|lotus|mosaic|pair|poorly|rainbow|roaring|row|silver(?:y|weave)?|small|snarling|spray|tailored|thick|tiny|trio|turquoise|yellowed)|(?:squared )?agonite (?:links|decorated)|alternating|an|(?:purple |blue )?and|ash|beaded fringe|blackened (?:steel(?: accents| bearing| with|$)|ironwood)|blue (?:gold|steel)|burnished golden|cascading layers|carved ivory|chain-lined|chitinous|(?:deep red|dull black|pale blue) cloth|cloudberry blossoms|colorful tightly|cotton candy|crimson steel|crisscrossed|curious design|curved|crystaline charm|dark (?:blue|green|grey|metals|windsteel) (?:and|exuding|glaes|hues|khor'vela|muracite|pennon|with)|dark supple|deepest|deeply blending|delicate|dusky (?:dreamweave|green-grey)|ebonwood$|emblazoned|enamel?led (?:steel|bronze)|etched|fine(?:-grained| black| crushed)|finely wrought|flame-kissed|forest|fused-together|fuzzy grey|gauze atop|gilded steel|glass eyeballs|glistening green|golden oak|grey fur|hammered|haralun|has|heavy (?:grey|pearl|silver)|horn|Ilithi cedar|inky black|interlocking silver|interwoven|iridescent|jagged interlocking plates|(?:soft dark|supple|thick|woven) (?:bolts|leather)|lightweight|long swaths|lustrous|kertig ravens|made|metal cogs|mirror-finished|mottled|multiple woods|naphtha|oak|oblong sanguine|one|onyx buttons|opposing images|overlapping|pale cerulean|pallid links|pastel-hued|pins|pitted (?:black iron|steel)|plush velvet|polished (?:bronze|hemlock|steel)|raccoon tails|ram's horns|rat pelts|raw|red and blue|rich (?:purple|golden)|riveted bindings|roughened|rowan|sanguine thornweave|scattered star|scorch marks|sculpted|shadows|shark cartilage|shifting (?:celadon|shades)|shipboard|(?:braided |cobalt |deep black |desert-tan |dusky red Taisidon |ebony |exquisite spider|fine leaf-green |flowing night|glimmering ebony |heavy |marigold |pale gold marquisette and virid |rich copper |spiral-braided |steel|unadorned black Musparan )?silk(?:cress)?|(?:coiled |shimmering )?silver(?:steel| and |y)?|sirese blue spun glitter|six crossed|slender|small bones|smoothly interlocking|snow leopard|soft brushed|somber black|sprawled|sun-bleached|steel links|stones|strips of|sunny yellow|teardrop plates|telothian|the|tiny (?:golden|indurium|scales|skull)|tightly braided|tomiek|torn|twists|two|undyed|vibrant multicolored|viscous|waves of|weighted|well-cured|white ironwood|windstorm gossamer|wintry faeweave|woven diamondwood))\b.*/.freeze

  # Derive the trailing noun of an item long-name (mirrors DRC.get_noun):
  # strip decoration/attachment flavor text first, so decorated items like
  # "a circle of colorful wool with a wool rug on it" resolve to "wool"
  # rather than the trailing "it".
  def self._noun(long_name)
    long_name.to_s.sub(FLAVOR_TEXT_PATTERN, "").strip.scan(/[a-z\-']+$/i).first
  end

  module DRC
    class << self
      def bput(*_args); 'Roundtime'; end
      def left_hand; $left_hand; end
      def right_hand; $right_hand; end
      def left_hand_noun; Harness._noun($left_hand); end
      def right_hand_noun; Harness._noun($right_hand); end
      def get_noun(long_name); Harness._noun(long_name); end

      # Keep in sync with lich-5 DRC.fix_dr_bullshit: a name of three or more words
      # shortened to its first and last words ("ball and chain" loses " and chain"),
      # as DRC.left_hand/DRC.right_hand show a held item.
      def fix_dr_bullshit(string)
        return string if string.split.length <= 2

        string = string.sub(' and chain', '') if string =~ /ball and chain/
        match = string.match(/(?<first>\S+) .* (?<last>\S+)/)
        return string unless match

        "#{match[:first]} #{match[:last]}"
      end

      # Simplified: the real DRC.remove_flavor_text (lich-5 common.rb) also applies
      # CustomSubstitutions patterns and does not strip. Don't write specs that depend
      # on either difference.
      def remove_flavor_text(item); item.to_s.sub(FLAVOR_TEXT_PATTERN, '').strip; end

      # Mirrors the real DRC.list_to_array: split a game item sentence on the
      # comma/and separators, keeping the article that begins each item (so
      # non-first items retain their leading space, exactly like production).
      def list_to_array(list)
        list.strip.split(%r{(?:,|(?:, |\s)?and\s?)(?:\s?<pushBold/>\s?)?(?=\s\ba\b|\s\ban\b|\s\bsome\b|\s\bthe\b)}i).reject(&:empty?)
      end

      # Mirrors the real DRC.list_to_nouns (lich-5 common.rb): the noun of each
      # item in a game list sentence, blanks dropped.
      def list_to_nouns(list)
        list_to_array(list).map { |long_name| get_noun(long_name) }.compact.reject { |noun| noun == '' }
      end

      def get_gems(*_args); []; end
      def get_town_name(name); name; end
      def text2num(text); text; end
      def message(*_args); end
      def wait_for_script_to_complete(*_args); end

      # Behaves like lich-5 DRC.verify_script (common.rb): true when every
      # named script exists (Script.exists?), otherwise reports each missing
      # one through Lich::Messaging.msg('bold', ...), as lich-5 does, and
      # returns false.
      def verify_script(script_names)
        Array(script_names)
          .reject { |name| Script.exists?(name) }
          .each { |name| Lich::Messaging.msg('bold', "DRC: Failed to find a script named '#{name}'") }
          .empty?
      end

      def fix_standing; end
      def play_song?(*_args); true; end
      def stop_playing; end
      def release_invisibility; end
      def beep; end
      def hide?(*_args); false; end
      def can_see_sky?(*_args); false; end
      def forage?(*_args); false; end
      def collect(*_args); end
      def kick_pile?(*_args); false; end
      def retreat(*_args); end
      def rummage(*_args); end
      def log_window(*_args); end
      def safe_pause_list(*_args); []; end
      def safe_unpause_list(*_args); end
    end
  end

  module DRCI
    # lich-5's default trash-receptacle nouns (common-items.rb TRASH_STORAGE).
    TRASH_STORAGE = %w[arms barrel basin basket bin birdbath bucket chamberpot gloop hole log puddle statue stump tangle tree turtle urn gelapod].freeze unless const_defined?(:TRASH_STORAGE)

    # lich-5's DRCI feed-name and stack-count constants (5.27.0
    # common-items.rb).
    FEED_NAME_ARTICLE = /\A(?:an?|some|the)\s+/i unless const_defined?(:FEED_NAME_ARTICLE)
    STACK_COUNT_PATTERN = /^You count out (\d+) pieces/ unless const_defined?(:STACK_COUNT_PATTERN)
    STACK_ONE_PART = 'There is only one part' unless const_defined?(:STACK_ONE_PART)
    STACK_COUNT_REPLIES = [STACK_COUNT_PATTERN, /^#{STACK_ONE_PART}/, /^I could not find/, /^What were you/].freeze unless const_defined?(:STACK_COUNT_REPLIES)

    class << self
      # lich-5's DRCI.thrown_away? (5.24.2+): whether an id was recorded as
      # thrown away. Nothing is, here; a spec stubs it.
      def thrown_away?(_id); false; end

      # lich-5's DRCI.trash_storage: the trash-receptacle nouns. The real one
      # adds the player's custom_trash_storage; here it is the defaults.
      #
      # @return [Array<String>]
      def trash_storage
        TRASH_STORAGE
      end

      # lich-5's DRCI.feed_full_name (5.27.0): a feed item's long name, else
      # its short name, without the leading article, lowercased.
      #
      # @param item [Lich::Common::Inventory::Item]
      # @return [String]
      def feed_full_name(item)
        (item.long || item.name).to_s.sub(FEED_NAME_ARTICLE, '').strip.downcase
      end

      # lich-5's DRCI.reachable_feed_item? (5.27.0): the item sits directly
      # in an open container, not one reached by an in_selector, not a trash
      # can, and was not thrown away.
      #
      # @param item [Lich::Common::Inventory::Item]
      # @return [Boolean]
      def reachable_feed_item?(item)
        bag = item.parent_item
        return false unless item.relation == 'in' && !bag.nil? && bag.container? && !bag.closed? && bag.in_selector.nil?

        !trash_storage.include?(bag.noun.to_s.downcase) && !thrown_away?(item.id)
      end

      # lich-5's DRCI.stacks_named (5.27.0): the reachable items whose full
      # name is exactly the one given, in feed order.
      #
      # @param full_name [String]
      # @param snapshot [#all, nil] nil asks Lich::Common::Inventory.refresh
      # @return [Array, nil] nil when the feed gives no listing
      def stacks_named(full_name, snapshot: nil)
        snapshot ||= Lich::Common::Inventory.refresh
        return nil unless snapshot

        wanted = full_name.to_s.sub(FEED_NAME_ARTICLE, '').strip.downcase
        snapshot.all.select { |item| reachable_feed_item?(item) && feed_full_name(item) == wanted }
      end

      # lich-5's DRCI.carried_named (5.27.0): the items in hand or reachable
      # whose noun is the name's last word (a trailing "s" aside) and whose
      # full name holds each other word, in feed order.
      #
      # @param name [String]
      # @param snapshot [#all, nil] nil asks Lich::Common::Inventory.refresh
      # @return [Array, nil] nil when the feed gives no listing; empty for a
      #   blank name
      def carried_named(name, snapshot: nil)
        snapshot ||= Lich::Common::Inventory.refresh
        return nil unless snapshot

        words = name.to_s.strip.sub(FEED_NAME_ARTICLE, '').downcase.split
        return [] if words.empty?

        noun = words.last.delete_suffix('s')
        snapshot.all.select do |item|
          item.noun.to_s.downcase.delete_suffix('s') == noun && (words[0..-2] - feed_full_name(item).split).empty? &&
            (item.held? || reachable_feed_item?(item))
        end
      end

      # lich-5's DRCI.count_stack (5.27.0): the pieces in one stack by id; 1
      # for a one-piece stack; 0 with no count.
      #
      # @param id [String, Integer]
      # @return [Integer]
      def count_stack(id)
        reply = DRC.bput("count ##{id.to_s.delete_prefix('#')}", *STACK_COUNT_REPLIES).to_s
        return 1 if reply.start_with?(STACK_ONE_PART)

        reply[STACK_COUNT_PATTERN, 1].to_i
      end

      # lich-5's DRCI.item_ref (common-items.rb, public since 5.15.0): an
      # item reference limited to the character's belongings, "my " once in
      # front, a "my ..." or "#<id>" reference as given, nil as nil.
      #
      # @param value [String, nil]
      # @return [String, nil]
      def item_ref(value)
        return value if value.nil? || value =~ /^(my |#)/i

        "my #{value}"
      end

      def in_hands?(*_args); false; end
      def in_left_hand?(*_args); false; end
      def in_right_hand?(*_args); false; end
      def exists?(*_args); false; end
      def tap(*_args); nil; end
      def lift?(*_args); false; end
      def wearing?(*_args); false; end
      def inside?(*_args); false; end
      def get_item?(*_args); true; end
      def get_item_safe(*_args); true; end
      def get_item_if_not_held?(*_args); true; end
      def get_item_unsafe(*_args); end
      def get_item(*_args); end
      def put_away_item?(*_args); true; end
      def put_away_item_unsafe?(*_args); true; end
      def remove_item?(*_args); true; end
      def wear_item?(*_args); true; end
      def lower_item?(*_args); true; end
      def stow_item?(*_args); true; end

      # lich-5's DRCI.item_named?(item, name): the name's last word is the
      # item's noun (ignoring case) and each other word is a word of its
      # name. The real rule also drops flavor text and a leading "my ".
      def item_named?(item, name)
        return false if item.nil? || name.nil?

        *words, noun = name.to_s.downcase.split
        return false unless noun && item.noun.to_s.casecmp?(noun)

        item_words = item.name.to_s.downcase.split
        words.all? { |word| item_words.include?(word) }
      end

      # lich-5's DRCI.stored_ids(name, container, snapshot:): the ids of the
      # items directly in a container that a name means, from a feed
      # snapshot. Specs stub the ids they need.
      def stored_ids(*_args, **_opts); []; end
      def stow_hand(*_args); true; end
      def stow_hands(*_args); true; end
      def untie_item?(*_args); true; end
      def tie_gem_pouch?(*_args); true; end
      def swap_out_full_gempouch?(*_args); true; end
      def fill_gem_pouch_with_container(*_args); end
      def open_container?(*_args); true; end
      def dispose_trash(*_args); end
      def note_thrown_away(*_args); end

      # lich-5's flush_worn_trashcan for a trash can that never confirms the
      # flush: the verb twice, then :unconfirmed (v5.26.0 common-items.rb
      # flush_worn_trashcan). A spec that needs another outcome stubs it.
      def flush_worn_trashcan(worn_trashcan, verb)
        2.times { DRC.bput("#{verb} my #{worn_trashcan}", /You drum/, /THUD/, /What were you/, /^You /) }
        :unconfirmed
      end

      def get_item_list(*_args); []; end
      def get_box_list_in_container(*_args); []; end
      def count_items_in_container(*_args); 0; end

      # lich-5's DRCI.count_items(item): TAPs the item and counts it in the
      # container the reply names; 0 here. Specs stub the count they need.
      def count_items(*_args); 0; end
      def count_item_parts(*_args); 0; end
      def count_all_boxes(*_args); 0; end
      def count_lockpick_container(*_args); 0; end

      # The ids of the items in hand, right hand first, as lich-5's
      # DRCI.held_ids (5.24.0+) reads them from the GameObj hands: an empty
      # hand (nil id) is skipped.
      #
      # @return [Array<String>]
      def held_ids
        [GameObj.right_hand, GameObj.left_hand].filter_map { |obj| obj.id&.to_s }.reject(&:empty?).uniq
      end

      # lich-5's DRCI.held_id (5.24.0+): the id of the one held item whose
      # noun is the name's last word. The real rule also checks the name's
      # other words.
      #
      # @param name [String, nil] the name; nil for any held item
      # @return [String, nil] the id; nil for no match or two matches
      def held_id(name = nil, except: [])
        skip = Array(except).map { |id| id.to_s.delete_prefix('#') }
        ids = [GameObj.right_hand, GameObj.left_hand].filter_map do |obj|
          id = obj.id&.to_s
          next if id.nil? || id.empty? || skip.include?(id)
          next if name && !obj.noun.to_s.casecmp?(name.to_s.split.last.to_s)

          id
        end.uniq
        ids.size == 1 ? ids.first : nil
      end

      # lich-5's DRCI.worn_ref (5.24.0+): "#<id>" when exactly one worn item
      # (GameObj.inv) has the name's words as whole words of its name, in
      # order and side by side, one of them its noun; else "my <name>".
      #
      # @param name [String, nil] the container name
      # @return [String, nil]
      def worn_ref(name)
        return nil if name.nil?

        name = name.to_s.strip
        return name if name =~ /\A(my |#)/i

        words = name.downcase.split
        matches = Array(GameObj.inv).select do |obj|
          item_words = obj.name.to_s.downcase.split
          words.include?(obj.noun.to_s.downcase) &&
            (0..(item_words.size - words.size)).any? { |i| item_words[i, words.size] == words }
        end
        matches.size == 1 ? "##{matches.first.id}" : "my #{name}"
      end

      # lich-5's DRCI.id_into_hand (5.24.0+): runs the block, then gives the
      # id of the one item in hand that was not held before it. Looks once:
      # the harness hands change as the block runs, so there is nothing to
      # wait for (a spec models a late hand update by not changing the hands).
      # name: matches the new item's noun to the name's last word only; the
      # real rule also checks the name's other words.
      #
      # @param name [String, nil] the new item must match it; nil for any
      # @param except [String, Array<String>] ids never returned
      # @param timeout [Numeric] accepted for the real signature; unused
      # @return [String, nil] the new id; nil when the block was falsy, nothing
      #   new arrived, or two new items did
      def id_into_hand(name: nil, except: [], timeout: 1)
        raise ArgumentError, 'DRCI.id_into_hand needs a block' unless block_given?

        _ = timeout
        skip = held_ids + Array(except).map { |id| id.to_s.delete_prefix('#') }
        return nil unless yield

        found = [GameObj.right_hand, GameObj.left_hand].select do |obj|
          id = obj.id&.to_s
          id && !id.empty? && !skip.include?(id) && (name.nil? || obj.noun.to_s.casecmp?(name.to_s.split.last.to_s))
        end
        ids = found.map { |obj| obj.id.to_s }.uniq
        ids.size == 1 ? ids.first : nil
      end
    end
  end

  module DRCC
    # Private-forge entry patterns, mirroring lich-5's public DRCC constants
    # (#1560). Scripts (forge) reference these directly instead of keeping
    # their own copy. Keep in sync with lich-5.
    PRIVATE_FORGE_ENTRY_SUCCESS = ['You head through', 'You walk', 'You go', 'Obvious exits'].freeze
    # lich-5's recipe-book replies (DRCC::BOOK_*), for scripts that turn and
    # study a book themselves.
    BOOK_CHAPTER_DISTRACTED = 'You are too distracted to be doing that right now'
    BOOK_CHAPTER2_SUCCESS = /^You turn your .* to chapter/
    BOOK_CHAPTER2_ALREADY = /^The .* is already turned to chapter/
    BOOK_PAGE_SUCCESS = /^You turn your .* to page/
    BOOK_PAGE_ALREADY = /^You are already on page/
    BOOK_DISCIPLINE_SUCCESS = /^You turn the .* to the section on/
    BOOK_STUDY_SUCCESS = /^Roundtime/
    PRIVATE_FORGE_ENTRY_BLOCKED = ["You don't have enough", 'The sentry blocks', 'cannot enter', 'You need to pay'].freeze

    # lich-5's crucible replies (common-crafting.rb, DRCC::TAP_CRUCIBLE_* and
    # DRCC::LOOK_CRUCIBLE_*), for scripts that check a crucible themselves
    # (makesteel). Keep in sync with lich-5.
    TAP_CRUCIBLE_NOT_FOUND = 'I could not'
    TAP_CRUCIBLE_SUCCESS = /You tap.*crucible/
    LOOK_CRUCIBLE_NOT_FOUND = '^I could not find'
    LOOK_CRUCIBLE_EMPTY = '^There is nothing in there'
    LOOK_CRUCIBLE_SEE_PATTERN = /^In the .* crucible you see (?<items>.*)\./

    # The game's bracketed private forge rental warning, mirroring lich-5's
    # DRCC::PRIVATE_FORGE_RENTAL_WARNING (v5.26.0). Scripts (forge, sew,
    # smelt) register their rental flag with it. Keep in sync with lich-5.
    PRIVATE_FORGE_RENTAL_WARNING = /^(?:<[^>]+>)*\[You have less than \d+ minutes remaining\.\s+If you wish to renew your rental/

    # Stand-in for lich-5's DRCC::ItemIdMemo (common-crafting.rb:106-210):
    # the ids of crafting items DRCC moved, shared by every DRCC caller.
    # Only the public calls scripts make are here, and they keep nothing; a
    # spec spies on them (allow / have_received), or hides the constant
    # (hide_const) for a lich-5 without the memo.
    class ItemIdMemo
      def forget(_id); end
      def dead?(_id); false; end
    end

    # lich-5's one shared memo (common-crafting.rb:213).
    CRAFTING_ITEM_IDS = ItemIdMemo.new

    # Stand-in for lich-5's DRCC::StudyInstructionsResult (v5.25.1
    # common-crafting.rb:1417-1427), what DRCC.study_instructions answers:
    # the same members and predicates. Keep in sync with lich-5. There is no
    # study_instructions double here: a spec stubs it, or ReplayCommons
    # routes it, because a script that checks DRCC.respond_to? for it (enchant
    # before its local copy was dropped) must not see one on every spec.
    StudyInstructionsResult = Data.define(:studied, :uses_left, :discarded) do
      def studied?
        studied
      end

      def discarded?
        discarded
      end
    end

    class << self
      def check_for_existing_sigil?(*_args); true; end
      def get_adjust_tongs?(*_args); true; end
      def stow_crafting_item(*_args); true; end
      def get_crafting_item(*_args); true; end

      def logbook_item(*_args); end
      def crafting_cost(*_args); 0; end
      def order_enchant(*_args); end
      def repair_own_tools(*_args); end
      def check_consumables(*_args); end
      def find_recipe2(*_args); end
      def find_grindstone(*_args); end
      def find_empty_crucible(*_args); end
      # lich-5's DRCC.empty_crucible?: whether the crucible here is empty
      # (it tilts or clears it first). Specs stub the answer they need.
      def empty_crucible?(*_args); true; end
      def find_enchanting_room(*_args); end
      def find_sewing_room(*_args); end
      # Station finders walk to a free room and say whether they found one
      # (lich-5 DRCC.find_wheel / find_loom_room return find_empty_room's
      # true, or false when the town has no such rooms or none is reachable).
      def find_wheel(*_args); true; end
      def find_loom_room(*_args); true; end
      def find_shaping_room(*_args); end
      def fount(*_args); end

      # Private-forge helpers, the same rules as lich-5 DRCC (#1560), so the
      # scripts' private-forge specs exercise the real settings resolution and
      # crafting-data lookups. Keep in sync with lich-5.
      def crafting_hometown(settings)
        settings.force_crafting_town || settings.hometown
      end

      # lich-5's DRCC.current_crafting_town (5.27.0 common-crafting.rb:2385):
      # the crafting town the character stands in, from the map, the room
      # title and the crafting data. Nil here, as in a room no town is found
      # for; a spec stubs the town it needs.
      #
      # @param _discipline [String]
      # @return [String, nil]
      def current_crafting_town(_discipline = 'blacksmithing'); end

      # lich-5's DRCC.crafting_town (5.27.0 common-crafting.rb:2441-2445):
      # the crafting hometown, or with +here+ the town the character stands
      # in ({current_crafting_town}), else the hometown. Keep in sync with
      # lich-5.
      #
      # @return [String]
      def crafting_town(settings, here: false, discipline: 'blacksmithing')
        return crafting_hometown(settings) unless here

        current_crafting_town(discipline) || crafting_hometown(settings)
      end

      def use_private_forge?(settings)
        settings.use_private_forge || settings.forge_use_private_forge || false
      end

      def private_forge_cost(settings)
        settings.forge_private_forge_cost || 50_000
      end

      def private_forge_room(hometown)
        get_data('crafting')['blacksmithing'][hometown]['private_forge']
      end

      def towns_with_private_forge
        get_data('crafting')['blacksmithing'].select { |_town, data| data['private_forge'] }.keys
      end

      def go_to_private_forge(hometown, settings)
        room = private_forge_room(hometown)
        return false unless room
        return false unless DRCM.ensure_copper_on_hand(private_forge_cost(settings), settings, hometown)

        DRCT.walk_to(room)
        return true if Room.current.id == room

        DRC.bput('go door', *PRIVATE_FORGE_ENTRY_SUCCESS, *PRIVATE_FORGE_ENTRY_BLOCKED, 'What were you')
        Room.current.id == room
      end

      # Private forge rental helpers (lich-5 v5.26.0). Inert seams: a spec
      # stubs the outcome it drives (allow(DRCC).to receive(...)), since
      # lich-5 covers the READ/MARK protocol itself. Not in a private forge,
      # no notice read, and a MARK that renewed, unless a spec says otherwise.
      def in_private_forge?; false; end
      def private_forge_rental_minutes_left(_notice = 'notice', now: nil); end
      def renew_private_forge_rental(_notice = 'notice'); :renewed; end
    end
  end

  module DRCM
    class << self
      def ensure_copper_on_hand(*_args); true; end
      def wealth(*_args); 0; end
      def check_wealth(*_args); 0; end
      def get_total_wealth(*_args); {}; end
      def convert_to_copper(amount, _denom = nil); amount.to_i; end
      def minimize_coins(*_args); []; end
      def deposit_coins(*_args); end
      def convert_currency(*_args); end
      def town_currency(*_args); end
      def withdraw_exact_amount?(*_args); true; end
      def debt(*_args); 0; end

      # Mirrors lich-5 DRCM.hometown_currency (common-money.rb): the town's
      # currency from the town data.
      def hometown_currency(hometown_name)
        get_data('town')[hometown_name]['currency']
      end
    end
  end

  module DRCT
    class << self
      def walk_to(*_args); true; end
      def tag_to_id(*_args); end
      def get_hometown_target_id(*_args); end
      def sell_item(*_args); end
      def sort_destinations(ids); ids; end
      def buy_item(*_args); end
      def order_item(*_args); end
      # lich-5's DRCT.order_item_result: :bought, :no_coins, :hands_full,
      # :unreachable or :timeout. Specs stub the outcome they need.
      def order_item_result(*_args); end
      def order_from_npc_result(*_args); end
      def find_empty_room(*_args); true; end
      def dispose(*_args); end
      def refill_lockpick_container(*_args); end
    end
  end

  module DRCH
    # Mirrors the tend-response pattern constants from lich-5 common-healing-data.rb
    # so scripts that reimplement a guarded tend (e.g. tendme's tend_wound_safely)
    # can reference them in tests.
    TEND_SUCCESS_PATTERNS = [
      /You work carefully at tending/,
      /You work carefully at binding/,
      /That area has already been tended to/,
      /That area is not bleeding/,
      /slips free/
    ].freeze

    TEND_FAILURE_PATTERNS = [
      /You fumble/,
      /too injured for you to do that/,
      /TEND allows for the tending of wounds/,
      /^You must have a hand free/,
      /^You carelessly attempt/,
      /^You foolishly attempt/
    ].freeze

    TEND_DISLODGE_PATTERNS = [
      /^You \w+ remove (a|the|some) (.*) from/,
      /^As you reach for the clay fragment/
    ].freeze

    class << self
      def check_health(*_args); { 'score' => 0, 'bleeders' => [], 'poisoned' => false, 'diseased' => false }; end
      def has_tendable_bleeders?(*_args); false; end
      def bind_wound(*_args); end
      def perceive_health(*_args); end
      def perceive_health_other(*_args); end
    end
  end

  module DRCA
    class << self
      def cast?(*_args); true; end
      def cast_spell?(*_args); true; end
      def prepare?(*_args); true; end
      def segue?(*_args); true; end
      def activate_khri?(*_args); true; end

      # As lich-5 DRCA.kneel_for_khri? decides it: a kneel_khri list names the
      # khri to kneel for (without "Khri "); any other value answers for all.
      #
      # @param kneel [Array<String>, Boolean] the kneel_khri setting
      # @param ability [String] the khri, e.g. "Khri Prowess"
      # @return [Boolean, Object] whether to kneel to activate it
      def kneel_for_khri?(kneel, ability)
        return kneel unless kneel.is_a?(Array)

        kneel.map(&:downcase).include?(ability.downcase.sub('khri ', ''))
      end

      def activate_barb_buff?(*_args); true; end
      def shatter_regalia?(*_args); true; end
      def cast_spell(*_args); end
      def cast_spells(*_args); end
      def do_buffs(*_args); end
      def check_discern(*_args); end
      def check_elemental_charge(*_args); end
      def check_to_harness(*_args); end
      def crafting_magic_routine(*_args); end
      def find_cambrinth(*_args); end
      def infuse_om(*_args); end
      def invoke(*_args); end
      def parse_regalia(*_args); end
      def perc_aura(*_args); end
      def perc_mana(*_args); end
      def release_cyclics(*_args); end
      def stow_cambrinth(*_args); end
      def update_avtalia(*_args); end

      # Same rule as lich-5 DRCA.spell_preparing: the prepared spell's name,
      # or nil when XMLData.prepared_spell is empty or 'None', so specs drive
      # it through XMLData.prepared_spell. Keep in sync with lich-5.
      #
      # @return [String, nil]
      def spell_preparing
        name = XMLData.prepared_spell
        name = nil if name.empty? || name.eql?('None')
        name
      end

      # Same rule as lich-5 DRCA.spell_preparing?. Keep in sync with lich-5.
      #
      # @return [Boolean] true while a spell is being prepared
      def spell_preparing?
        !spell_preparing.nil?
      end

      # Same rule as lich-5 DRCA.day_night_ok? (#1691), so specs exercise the
      # real skip logic. Keep in sync with lich-5.
      def day_night_ok?(data)
        sun = UserVars.sun || {}
        return false if data['night'] && !sun['night']
        return false if data['day'] && !sun['day']

        true
      end
    end
  end

  module DRCS
    class << self
      def summon_weapon(*_args); end
      def summon_admittance(*_args); end
      def break_summoned_weapon(*_args); end
      def pull_summoned_weapon(*_args); end
      def push_summoned_weapon(*_args); end
      def shape_summoned_weapon(*_args); end
      def turn_summoned_weapon(*_args); end
    end
  end

  module DRCMM
    class << self
      def any_celestial_object?(*_args); false; end
      def bright_celestial_object?(*_args); false; end
      def check_moonwatch(*_args); true; end
      def hold_moon_weapon?(*_args); false; end
      def wear_moon_weapon?(*_args); false; end
      def moon_used_to_summon_weapon(*_args); end
      def drop_moon_weapon?(*_args); false; end
      def get_telescope?(*_args); true; end
      def store_telescope?(*_args); true; end
      def get_div_tool?(*_args); true; end
      def store_div_tool?(*_args); true; end
      def observe(*_args); end
      def predict(*_args); end
      def study_sky(*_args); end
      def align(*_args); end
      def roll_bones(*_args); end
      def use_div_tool(*_args); end
      def center_telescope(*_args); end
      def peer_telescope(*_args); []; end
      def update_astral_data(data, *_args); data; end
      def set_moon_data(data); data; end
    end
  end

  module DRCTH
    # lich-5's DRCTH::CommuneSenseResult (common-theurgy.rb, v5.27.0): the
    # parsed COMMUNE SENSE reply. captured false means no full reply was
    # read (commune_ready is then false too, and the lists may be partial).
    class CommuneSenseResult
      attr_reader :active_communes, :recent_communes, :commune_ready, :captured

      def initialize(active_communes: [], recent_communes: [], commune_ready: true, captured: true)
        @active_communes = active_communes.freeze
        @recent_communes = recent_communes.freeze
        @commune_ready = commune_ready
        @captured = captured
      end

      def commune_ready?
        @commune_ready
      end

      def captured?
        @captured
      end

      def [](key)
        send(key.to_sym)
      end
    end

    class << self
      def sprinkle_holy_water?(*_args); true; end
      def wave_incense?(*_args); true; end
      def empty_cleric_hands(*_args); end

      # A full COMMUNE SENSE reply that says every commune is ready; a spec
      # that needs another reading stubs it.
      def commune_sense; CommuneSenseResult.new; end
    end
  end

  module Lich
    # lich-5's SQLite helper (lib/common/sqlite_connection.rb); a plain
    # connection here. A spec that needs Lich's busy handler stubs it.
    def self.open_sqlite_db(path)
      SQLite3::Database.new(path)
    end

    module Messaging
      def self.msg(*_args); end
      def self.monsterbold(text); text; end
      def self.stream_window(*_args); end
    end

    # lich-5's Lich::Common::Inventory read model (lib/common/inventory.rb).
    # refresh answers nil, as it does when the extended feed is absent; a
    # spec that needs a snapshot stubs it. feed_available? and current
    # answer as with no feed seen (false, no snapshot).
    module Common
      module Inventory
        def self.refresh(*_args); end
        def self.feed_available?; false; end
        def self.current; end
      end

      # lich-5's user-regex timeout (lib/common/user_defs.rb), present from
      # Lich 5.23.0, the dr-scripts floor.
      module UserDefs
        REGEX_TIMEOUT_SECONDS = 1.0 unless const_defined?(:REGEX_TIMEOUT_SECONDS)
      end
    end

    module Util
      # lich-5's Lich::Util::CommandCapture (5.25.1+): the lines of a reply and
      # whether it arrived whole (:complete) or not (:no_start, :no_end).
      unless const_defined?(:CommandCapture)
        CommandCapture = Struct.new(:lines, :status, keyword_init: true) do
          def complete?
            status == :complete
          end
        end
      end

      def self.issue_command(*_args); []; end
      def self.capture_command(*_args, **_opts); CommandCapture.new(lines: [], status: :no_start); end
    end

    module DragonRealms
      # Copy of lich-5's static skill table (lib/dragonrealms/drinfomon/
      # drvariables.rb, DR_SKILLS_DATA[:skillsets]) for scripts that map a
      # skill name to its skillset without the live DRSkill list.
      DR_SKILLS_DATA = {
        skillsets: {
          "Armor"    => ["Shield Usage", "Light Armor", "Chain Armor", "Brigandine", "Plate Armor", "Defending", "Conviction"].freeze,
          "Lore"     => ["Alchemy", "Appraisal", "Enchanting", "Engineering", "Forging", "Outfitting", "Performance", "Scholarship", "Tactics", "Empathy", "Bardic Lore", "Trading", "Mechanical Lore"].freeze,
          "Weapon"   => ["Parry Ability", "Small Edged", "Large Edged", "Twohanded Edged", "Small Blunt", "Large Blunt", "Twohanded Blunt", "Slings", "Bow", "Crossbow", "Staves", "Polearms", "Light Thrown", "Heavy Thrown", "Brawling", "Offhand Weapon", "Melee Mastery", "Missile Mastery", "Expertise"].freeze,
          "Magic"    => ["Primary Magic", "Arcana", "Attunement", "Augmentation", "Debilitation", "Targeted Magic", "Utility", "Warding", "Sorcery", "Astrology", "Summoning", "Theurgy", "Inner Magic", "Inner Fire", "Lunar Magic", "Elemental Magic", "Holy Magic", "Life Magic", "Arcane Magic"].freeze,
          "Survival" => ["Evasion", "Athletics", "Perception", "Stealth", "Locksmithing", "Thievery", "First Aid", "Outdoorsmanship", "Skinning", "Instinct", "Backstab", "Thanatology"].freeze
        }.freeze
      }.freeze unless const_defined?(:DR_SKILLS_DATA)

      # Fake lich-5 SlackBot (lib/dragonrealms/commons/slackbot.rb), with no
      # network or lnet dependency. Every instance is kept in .instances and
      # records its direct_message calls in #dm_calls; .next_initialized sets
      # what #initialized? returns for the next instance built.
      class SlackBot
        class << self
          attr_accessor :next_initialized
          attr_reader :instances
        end
        @instances = []

        attr_reader :dm_calls

        def initialize
          @initialized = self.class.next_initialized
          @dm_calls = []
          self.class.instances << self
        end

        def initialized?
          @initialized
        end

        def direct_message(username, message)
          @dm_calls << [username, message]
          { 'ok' => true }
        end
      end

      # Stand-in for lich-5's CreatureInstance (lib/dragonrealms/creature.rb).
      # Seed it with Creature._set_room. The two classification flags a spec
      # sets are :dead (dead: keyword, default false) and :hostile (hostile:
      # keyword, default true, as for every creature a hunt fights); every
      # other flag reads false, as an unreported flag does in lich-5.
      class CreatureInstance
        NAME_ARTICLE = /\A(?:an?|the|some)\s+/i.freeze

        attr_reader :id, :noun, :name

        # @param id [Integer, nil] server creature id.
        # @param noun [String, nil] link noun.
        # @param name [String, nil] display name.
        # @param dead [Boolean] whether <crtrStatus> reports it dead.
        # @param hostile [Boolean] whether <crtrStatus> reports it hostile.
        # @param noun_from_server [Boolean] false models the legacy stream,
        #   where Lich derives the noun from the name's last word instead of
        #   reading a link noun.
        # @param statuses [Array<String>] statuses <crtrStatus> reports, e.g.
        #   ['hidden'], as lich-5 stores them (lowercase strings).
        def initialize(id, noun, name, dead: false, hostile: true, noun_from_server: true, statuses: [], disengaged: false)
          @id = id
          @noun = noun
          @name = name
          @dead = dead
          @hostile = hostile
          @disengaged = disengaged
          @noun_from_server = noun_from_server
          @statuses = statuses.map { |status| status.to_s.downcase }.freeze
        end

        # Classification flag check, as lich-5 CreatureInstance#crtr_flag?.
        #
        # @param key [String, Symbol] classification key, e.g. :dead.
        # @return [Boolean] true only for :dead / :hostile / :disengaged when
        #   seeded so (lich-5 sets :disengaged from <crtrStatus disengaged="1">:
        #   the creature is not engaged with this character).
        def crtr_flag?(key)
          case key.to_sym
          when :dead then @dead == true
          when :hostile then @hostile == true
          when :disengaged then @disengaged == true
          else false
          end
        end

        # Whether a status is active, as lich-5 CreatureInstance#has_status?.
        # The harness keeps the seeded statuses and never expires them.
        #
        # @param status [String, Symbol] canonical status name, e.g. 'hidden'.
        # @return [Boolean]
        def has_status?(status)
          @statuses.include?(status.to_s.downcase)
        end

        # Whether a status or classification flag is active, as lich-5
        # CreatureInstance#flag_active?: a seeded status or a classification
        # flag.
        #
        # @param key [String, Symbol] status or classification key.
        # @return [Boolean]
        def flag_active?(key)
          has_status?(key) || crtr_flag?(key)
        end

        # The DragonRealms attack rule from lich-5: not reported dead.
        #
        # @return [Boolean]
        def valid_target?
          !crtr_flag?(:dead)
        end

        # Keep in sync with lich-5 CreatureInstance#matches?.
        def matches?(entry)
          wanted = entry.to_s.strip.downcase.squeeze(' ').sub(NAME_ARTICLE, '')
          return false if wanted.empty?
          return true if @noun_from_server && @noun&.downcase == wanted

          full = @name.to_s.strip.downcase.squeeze(' ').sub(NAME_ARTICLE, '')
          return false if full.empty?
          return true if full == wanted

          wanted.include?(' ') && " #{full} ".include?(" #{wanted} ")
        end
      end

      # Stand-in for lich-5's creature registry (lib/dragonrealms/creature.rb
      # over lib/common/creature/creature_base.rb). Seed the room roster with
      # CreatureInstance objects (above) through _set_room.
      #
      # in_room and targets honour their status filters the way lich-5's
      # apply_filters does: filters are ANDed, a 'not_' prefix negates one,
      # and a filter outside lich-5's vocabulary (KNOWN_FLAG_NAMES) makes the
      # whole query return [] even when negated. targets first keeps only
      # valid, hostile creatures (lich-5 also counts a sympathetic creature
      # that was once hostile, and a creature with no <crtrStatus> yet that
      # GameObj.targets lists; the harness models neither). _set_room refuses
      # entries that do not answer the flag queries (a bare OpenStruct).
      #
      # Every call is also recorded (in _in_room_filters / _targets_filters)
      # so a spec can assert the script asked for the right filters. []
      # resolves a seeded creature by its id.
      module Creature
        # lich-5 CreatureBase::KNOWN_FLAG_NAMES: the <crtrStatus> status
        # spellings, the timed message statuses and the classification keys.
        KNOWN_FLAG_NAMES = %w[
          immobilized webbed sleeping disoriented stunned rooted calm kneeling
          prone sitting flying hovering hidden
          breeze bind web entangle hypnotism mass_calm sleep enraged roundtime dazed
          silenced slowed crippled limb_favored amputated blind sunburst
          poisoned
          hostile disengaged dead sympathetic ascended inferior ascension_boss
          mini_boss challenging rider mount
        ].freeze

        @@_room = []
        @@_in_room_filters = []
        @@_targets_filters = []

        def self._reset
          @@_room = []
          @@_in_room_filters = []
          @@_targets_filters = []
        end

        # Seed the roster.
        #
        # @param creatures [Array<CreatureInstance>] the room's creatures, in
        #   room-feed order.
        # @raise [ArgumentError] for an entry that does not answer the flag
        #   queries in_room/targets make (a bare OpenStruct would answer nil
        #   and drop out of targets silently).
        # @return [Array<CreatureInstance>]
        def self._set_room(creatures)
          stray = creatures.reject { |creature| creature.respond_to?(:flag_active?) && creature.respond_to?(:valid_target?) }
          raise ArgumentError, "Creature._set_room takes CreatureInstance entries, got #{stray.inspect}" unless stray.empty?

          @@_room = creatures
        end

        def self._in_room_filters
          @@_in_room_filters
        end

        def self._targets_filters
          @@_targets_filters
        end

        # Every seeded creature that passes the filters.
        #
        # @param filters [Array<String, Symbol>] ANDed status/classification
        #   filters, optionally prefixed with 'not_'.
        # @return [Array<CreatureInstance>]
        def self.in_room(*filters)
          @@_in_room_filters << filters
          _apply_filters(@@_room.dup, filters)
        end

        # Seeded creatures that are valid, hostile targets and pass the
        # filters.
        #
        # @param filters [Array<String, Symbol>] as for in_room.
        # @return [Array<CreatureInstance>]
        def self.targets(*filters)
          @@_targets_filters << filters
          candidates = @@_room.select { |creature| creature.valid_target? && creature.crtr_flag?(:hostile) }
          _apply_filters(candidates, filters)
        end

        # lich-5 CreatureBase apply_filters: ANDed, 'not_' negates, an unknown
        # filter matches nothing.
        #
        # @param candidates [Array<CreatureInstance>]
        # @param filters [Array<String, Symbol>]
        # @return [Array<CreatureInstance>]
        def self._apply_filters(candidates, filters)
          filters.each do |filter|
            negate = filter.to_s.start_with?('not_')
            key = negate ? filter.to_s.delete_prefix('not_') : filter.to_s
            return [] unless KNOWN_FLAG_NAMES.include?(key)

            candidates = candidates.select { |creature| creature.flag_active?(key) != negate }
          end
          candidates
        end

        def self.[](id)
          @@_room.find { |creature| creature.id == id }
        end
      end
    end
  end
end

# Replay support (see each file's header): a model of lich-5's ArgParser for
# parse_args, a game played from real log lines that answers DRC.bput and
# fput, an API-level model of the commons helpers a crafting script calls,
# and transcript fixtures that script a replay from a real run.
require_relative 'arg_parser_model'
require_relative 'replay_game'
require_relative 'replay_commons'
require_relative 'replay_transcript'
