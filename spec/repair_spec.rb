require 'fileutils'
require 'ostruct'
require 'tmpdir'
require 'yaml'

require_relative 'spec_helper'
require_relative 'support/repair_default_use_examples'

# Load the Repair class without executing repair.lic's top-level code. The
# shared game doubles (DRCC.get_crafting_item / stow_crafting_item, DRCI, etc.)
# come from test/test_harness.rb via spec_helper -- per the spec_helper header,
# they must never be reopened here; examples override them with `allow(...)`.
load_lic_class('repair.lic', 'Repair')

# A `;repair ...` run started the way Lich starts it: Repair.new with the words
# in $script_vars, parsed like lich-5's ArgParser. Only what the script reaches
# out to is stubbed: the game (DRC.bput, fput, pause), walking, the bank, the
# item helpers it calls (DRCI), the gear (EquipmentManager), the settings and
# data/base-town.yaml. Every step is read back in order.
#
# The repairers are modelled from the replies the script waits for: an item
# given ("give my <item> to <repairer>") is quoted a price; given again ("give
# <repairer>") it stays there and a ticket comes back ("Please don't lose this
# ticket!"); each ticket handed in ("give my ticket to <repairer>") brings the
# oldest item back into the right hand. The quote's shape is the logged
# Catrox quote (2026-12-09) with the item and price changed.
RSpec.shared_context 'a ;repair run' do
  let(:town_data) { YAML.load_file(File.expand_path('../data/base-town.yaml', __dir__), aliases: true) }

  # Gear as EquipmentManager#items gives it. The shield is marked skip_repair.
  let(:mortar) { OpenStruct.new(adjective: 'stone', name: 'mortar', short_name: 'stone.mortar', short_regex: /\bstone.*\bmortar/i, skip_repair: false) }
  let(:hauberk) { OpenStruct.new(adjective: 'mail', name: 'hauberk', short_name: 'mail.hauberk', short_regex: /\bmail.*\bhauberk/i, skip_repair: false) }
  let(:shield) { OpenStruct.new(adjective: 'target', name: 'shield', short_name: 'target.shield', short_regex: /\btarget.*\bshield/i, skip_repair: true) }
  let(:gear) { [mortar, hauberk, shield] }

  # <Character>-setup.yaml: a three-hour repair_timer, 20,000 copper to take
  # to the repairer, 3 copper to keep after the deposit.
  let(:settings) do
    OpenStruct.new(hometown: 'Crossing', repair_timer: 10_800, repair_withdrawal_amount: 20_000, sell_loot_money_on_hand: '3 copper',
                   crafting_container: 'backpack', crafting_items_in_container: [], sort_auto_head: true)
  end
  let(:last_repair) { Time.now - (4 * 3600) }

  let(:script_dir) { Dir.mktmpdir('repair-spec') }
  let(:steps) { [] }
  let(:snaps) { [] }
  let(:messages) { [] }
  # Items at each repairer, oldest first: one ticket each.
  let(:at_repairer) { Hash.new { |items, repairer| items[repairer] = [] } }
  # Names a plain get does not find, and names TAP finds.
  let(:missing) { [] }
  let(:carried) { [] }
  # The name an item got by a tool word has in hand, where the two differ
  # ('tong' => 'steel tongs'); else the word itself.
  let(:hand_names) { {} }
  # Replies per game command, in order; none left is the model's reply.
  let(:game) { {} }
  # The room the last walk ended in; room 1 (the harness's Room.current)
  # before any walk.
  let(:location) { { room: 1 } }

  let(:equipment) do
    double('EquipmentManager', items: gear).tap do |manager|
      allow(manager).to receive(:wear_equipment_set?) do |set|
        step("wear #{set} set")
        true
      end
      allow(manager).to receive(:empty_hands) do
        step('empty hands')
        $right_hand = nil
        $left_hand = nil
        true
      end
      allow(manager).to receive(:get_item?) do |item|
        step("get #{item.adjective} #{item.name}")
        $right_hand = "#{item.adjective} #{item.name}"
        true
      end
      allow(manager).to receive(:return_held_gear) do
        step('return held gear')
        $right_hand = nil
        true
      end
    end
  end

  around do |example|
    saved = $HOMETOWN_REGEX
    $HOMETOWN_REGEX = Regexp.union(town_patterns.values)
    example.run
  ensure
    $HOMETOWN_REGEX = saved
  end

  before do
    $parse_args_model = true
    stub_const('SCRIPT_DIR', script_dir)
    FileUtils.mkdir_p(File.join(script_dir, 'profiles'))
    $test_data = OpenStruct.new(town: town_data,
                                crafting: { 'blacksmithing' => { 'Crossing' => { 'finisher-room' => 8776, 'finisher-number' => 6 } } })
    UserVars.repair_timer_snap = last_repair
    $right_hand = nil
    $left_hand = nil

    allow(DRC).to receive(:get_town_name) { |text| town_patterns.find { |_town, pattern| pattern =~ text.to_s }&.first }
    allow(DRC).to receive(:message) { |text| messages << text }
    allow(DRC).to receive(:bput) do |command, *patterns|
      step(command)
      answer(command, patterns)
    end
    allow(DRCT).to receive(:walk_to) do |room|
      step("walk to #{room}")
      location[:room] = room
      true
    end
    # Where the walks left you.
    allow(Room).to receive(:current) { OpenStruct.new(id: location[:room]) }
    allow(DRCM).to receive(:ensure_copper_on_hand) do |copper, settings, town = nil|
      step("withdraw #{copper} copper in #{town || settings.hometown}")
      true
    end
    allow(DRCM).to receive(:deposit_coins) do |keep, settings|
      step("deposit all but #{keep} copper in #{settings.hometown}")
    end
    allow(DRCI).to receive(:stow_item?) do |item|
      step("stow #{item}")
      $right_hand = nil
      true
    end
    allow(DRCI).to receive(:exists?) do |item|
      repairer = item[/\A(\S+) ticket\z/, 1]
      repairer ? at_repairer[repairer].any? : carried.include?(item)
    end
    allow(DRCI).to receive(:get_item?) do |item, container = nil|
      step(container ? "get #{item} from #{container}" : "get #{item}")
      next false if missing.include?(item)

      $right_hand = hand_names.fetch(item, item)
      true
    end
    allow(DRCI).to receive(:put_away_item?) do |item, container|
      step("put #{item} in #{container}")
      $right_hand = nil
      true
    end
    allow(DRCI).to receive(:get_item) { |item, container| step("get #{item} from #{container}") }
    allow(DRCC).to receive(:check_consumables) { |item, *_rest| step("check #{item}") }
    allow(EquipmentManager).to receive(:new).and_return(equipment)

    allow_any_instance_of(Repair).to receive(:get_settings).and_return(settings)
    allow_any_instance_of(Repair).to receive(:fput) { |_repair, command| step(command) }
    allow_any_instance_of(Repair).to receive(:pause) { |_repair, seconds| step("pause #{seconds}") }
  end

  after do
    FileUtils.rm_rf(script_dir)
    $right_hand = nil
    $left_hand = nil
  end

  # Records a step, and the snap as it stood when the step was taken. A run
  # that keeps sending commands fails rather than hangs.
  def step(text)
    raise "still sending commands after 500: #{steps.last(5)}" if steps.size > 500

    steps << text
    snaps << UserVars.repair_timer_snap
  end

  # The next reply to the command: the one listed in `game`, else the
  # repairer model's. Matched the way DRC.bput matches: the first pattern
  # that matches gives back what it matched, none gives ''.
  def answer(command, patterns)
    line = Array(game[command]).shift || model_reply(command)
    hit = patterns.flatten.lazy.map { |pattern| line.to_s.match(pattern.is_a?(Regexp) ? pattern : /#{pattern}/i) }.find(&:itself)
    hit ? hit[0] : ''
  end

  def model_reply(command)
    case command
    when /\Agive my ticket to (\S+)\z/
      $right_hand = at_repairer[Regexp.last_match(1)].shift
      $right_hand ? "#{Regexp.last_match(1)} takes your ticket" : ''
    when /\Agive my (.+) to (\S+)\z/
      %(#{Regexp.last_match(2)} looks over the #{Regexp.last_match(1)} and says, "That will cost 1250 Kronars to repair.  ) +
        %(Just give it to me again if you want, and I'll have it ready in 10 roisaen.")
    when /\Agive (\S+)\z/
      at_repairer[Regexp.last_match(1)] << $right_hand
      $right_hand = "#{Regexp.last_match(1)} ticket"
      "Please don't lose this ticket!"
    when /\Aget my (\S+) ticket\z/
      next_ticket(Regexp.last_match(1))
    when 'time'
      'It is currently spring and it is night.'
    else
      ''
    end
  end

  def next_ticket(repairer)
    return 'What were you referring to?' if at_repairer[repairer].empty?

    $right_hand = "#{repairer} ticket"
    "You get a #{repairer} ticket from inside your pack."
  end

  def run_repair(words = '')
    $script_vars = ArgParserModel.script_vars(words)
    Repair.new
  end

  # The steps of a full run at Catrox in Crossing, both items repaired.
  let(:full_run_at_catrox) do
    [
      'wear standard set', 'empty hands',
      'withdraw 20000 copper in Crossing',
      'walk to 19093',
      'get stone mortar', 'give my stone.mortar to Catrox', 'give Catrox', 'stow ticket',
      'get mail hauberk', 'give my mail.hauberk to Catrox', 'give Catrox', 'stow ticket',
      'deposit all but 3 copper in Crossing',
      'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'empty hands',
      'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'empty hands',
      'get my Catrox ticket',
      'wear standard set',
      'sort auto head'
    ]
  end
end

RSpec.describe Repair do
  # The methods under test read only @disciplines / @settings (build_tool_lists)
  # and @toolbelts_list / @toolset_list / @bag / @bag_items (smart_get/stow), so
  # a bare allocated instance with those injected isolates the belt logic.
  let(:repair) { Repair.allocate }

  # Real discipline order from Repair#initialize; the new sub-discipline belts
  # (carving/shaping/tinkering) live between forging and outfitting.
  let(:disciplines) { %w[forging tinkering carving shaping outfitting alchemy enchanting engineering] }

  # lich-5 DRC.get_town_name (common.rb:684) over an excerpt of
  # $HOMETOWN_REGEX_MAP (drvariables.rb:236): the first town whose pattern
  # matches the text, else nil.
  let(:town_patterns) do
    {
      'Crossing'      => /^(cross(ing)?)$/i,
      'Leth Deriel'   => /^(leth( deriel)?)$/i,
      'Shard'         => /^(shard)$/i,
      'Riverhaven'    => /^(river|haven|riverhaven)$/i,
      'Therenborough' => /^(theren(borough)?)$/i,
      'Langenfirth'   => /^(lang(enfirth)?)$/i,
      "Mer'Kresh"     => /^(mer'?kresh)$/i,
      'Hibarnhvidar'  => /^(hib(arnhvidar)?)$/i,
      'Fang Cove'     => /^(fang( cove)?)$/i,
      'Throne City'   => /^(throne( city)?)$/i
    }
  end

  # ;repair with no words: every gear item not marked skip_repair, handed in
  # and collected at the repair town's repairer, on repair_timer. The same run
  # crossing-repair makes (the shared default-use examples at the end hold it
  # to every step).
  describe 'the full run (;repair)' do
    include_context 'a ;repair run'

    it "wears the standard set, banks, hands every gear item not marked skip_repair to the town's repairer, deposits, collects, then sorts" do
      expect { run_repair }.not_to raise_error

      expect(steps).to eq(full_run_at_catrox)
      expect(messages).to be_empty
    end

    # One line on every timer-skipped plain run (user decision, review of
    # #8292): Lich does not say whether a player typed it or a script (t2)
    # started it, so it prints for a script's run too. training-manager runs
    # crossing-repair, which stays silent.
    it 'sends nothing to the game while repair_timer has not run out, and says why in one line' do
      UserVars.repair_timer_snap = Time.now - 3600

      expect { run_repair }.to raise_error(SystemExit)
      expect(messages).to eq(['Repair not due: last repair 60 min ago (repair_timer 180 min). Add force to repair now.'])
      expect(steps).to be_empty
    end

    it 'says repair_timer is not set when it is blank' do
      settings.repair_timer = nil

      expect { run_repair }.to raise_error(SystemExit)
      expect(messages).to eq(['Repair not due: repair_timer is not set. Add force to repair now.'])
    end

    it 'names repair_heuristic_gear in the line when the heuristic is set and finds nothing worn' do
      UserVars.repair_timer_snap = Time.now - 3600
      settings.repair_heuristic_gear = ['shield']
      settings.repair_heuristic_threshold = 3
      game['appraise my shield quick'] = ['You think the shield is worth about 50 kronars and is in good condition.']

      expect { run_repair }.to raise_error(SystemExit)
      expect(messages.last).to eq('Repair not due: last repair 60 min ago (repair_timer 180 min), and repair_heuristic_gear shows nothing worn enough. Add force to repair now.')
    end

    it 'runs with force_repair, or force, although repair_timer has not run out' do
      UserVars.repair_timer_snap = Time.now - 3600

      expect { run_repair('force_repair') }.not_to raise_error
      expect(steps).to eq(full_run_at_catrox)
      steps.clear
      at_repairer.clear
      expect { run_repair('force') }.not_to raise_error
      expect(steps).to eq(full_run_at_catrox)
    end

    # Ledger C1/D6: repair.lic repaired on every run when repair_timer was not
    # set; crossing-repair only when forced or the heuristic called for it.
    it 'repairs on a blank repair_timer only when forced' do
      settings.repair_timer = nil
      UserVars.repair_timer_snap = Time.now - (365 * 86_400)

      expect { run_repair }.to raise_error(SystemExit)
      expect(steps).to be_empty
      expect { run_repair('force') }.not_to raise_error
      expect(steps).to eq(full_run_at_catrox)
    end

    it 'repairs on a blank repair_timer when the heuristic calls for it' do
      settings.repair_timer = nil
      settings.repair_heuristic_gear = ['shield']
      settings.repair_heuristic_threshold = 2
      game['appraise my shield quick'] = ['You think the shield is worth about 50 kronars and is badly damaged.']

      expect { run_repair }.not_to raise_error
      expect(steps).to eq(['appraise my shield quick'] + full_run_at_catrox)
    end

    # The drop_off town is for pick_up; a full run collects its own tickets.
    it 'leaves the remembered drop_off town alone' do
      UserVars.last_repair_town = 'Shard'

      run_repair
      expect(steps).to include('walk to 19093')
      expect(UserVars.last_repair_town).to eq('Shard')
    end

    # Bug B6: repair.lic wrote the snap as the run started, before anything
    # was handed in. training-manager (repair_every) counts a forced run as
    # finished only when UserVars.repair_timer_snap changed during it.
    it 'writes UserVars.repair_timer_snap only at the end of a finished run' do
      run_repair

      expect(snaps[0...-1]).to all(eq(last_repair))
      expect(UserVars.repair_timer_snap).to be_within(5).of(Time.now)
    end

    it 'leaves UserVars.repair_timer_snap alone when the run stops' do
      allow(DRCT).to receive(:walk_to).and_return(false)

      expect { run_repair }.to raise_error(SystemExit)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    # Bug A6: the old pick-up exited when no ticket was carried, before
    # `sort auto head` and before anything noted the run as done.
    it 'still deposits, resets the timer and sorts when no item needed repair' do
      game['give my stone.mortar to Catrox'] = ["I will not repair something that isn't broken"]
      game['give my mail.hauberk to Catrox'] = ["I will not repair something that isn't broken"]

      expect { run_repair }.not_to raise_error
      expect(steps.last(4)).to eq(['deposit all but 3 copper in Crossing', 'get my Catrox ticket', 'wear standard set', 'sort auto head'])
      expect(UserVars.repair_timer_snap).to be_within(5).of(Time.now)
    end

    # Bug B10: lich-5's DRCI.give_item? had no reply for want of coin, so the
    # old hand-in waited out its timeout and put the item back without a word.
    it 'fetches the coin the repairer asks for, walks back and hands the item in again' do
      quote = %(Catrox looks over the hauberk and says, "That will cost 243909 Kronars to repair.  ) +
              %(Just give it to me again if you want, and I'll have it ready in 10 roisaen.")
      gear.delete(mortar)
      game['give my mail.hauberk to Catrox'] = [quote, quote]
      game['give Catrox'] = [%(Catrox mutters, "You will need more coin if I am to be repairing that!")]

      expect { run_repair }.not_to raise_error
      expect(steps).to include('give my mail.hauberk to Catrox', 'withdraw 243909 copper in Crossing', 'walk to 19093')
      expect(steps.count('give my mail.hauberk to Catrox')).to eq(2)
      expect(messages).to eq(['Fetched 243909 copper to repair your mail.hauberk; going back to Catrox.'])
    end

    # Review of #8292 (F1): the walk back from the bank failed and the mortar was
    # put away, so the run went on: it gave the hauberk to a Catrox who was not
    # there, deposited, and reset repair_timer as if the gear were repaired.
    it 'stops when the walk back from the bank fails: no further hand-in, no deposit, the timer kept' do
      quote = %(Catrox looks over the mortar and says, "That will cost 243909 Kronars to repair.  ) +
              %(Just give it to me again if you want, and I'll have it ready in 10 roisaen.")
      game['give my stone.mortar to Catrox'] = [quote]
      game['give Catrox'] = [%(Catrox mutters, "You will need more coin if I am to be repairing that!")]
      walks = 0
      allow(DRCT).to receive(:walk_to) do |room|
        step("walk to #{room}")
        walked = (walks += 1) == 1
        location[:room] = room if walked
        walked
      end

      expect { run_repair }.to raise_error(SystemExit)
      expect(steps).to include('withdraw 243909 copper in Crossing', 'empty hands')
      # The last check before it ends: the game answers, no ticket is out, the set is worn.
      expect(steps.last(5)).to eq(['walk to 19093', 'empty hands', 'time', 'wear standard set', 'look at my first Catrox ticket'])
      expect(steps).not_to include('give my mail.hauberk to Catrox')
      expect(steps.grep(/\Adeposit/)).to be_empty
      expect(messages).to eq(['Fetched 243909 copper to repair your stone.mortar; going back to Catrox.',
                              'Could not walk back to Catrox to repair your stone.mortar. Stopping repair.',
                              'Once that is sorted out, run ;repair force to finish repairing and collect any tickets.'])
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    # Bug A4: the ticket's stow was not checked, so the next item was got
    # with the ticket still in hand.
    it 'stops, collecting the tickets already out, when a ticket cannot be put away' do
      allow(DRCI).to receive(:stow_item?) do |item|
        step("stow #{item}")
        false
      end

      expect { run_repair }.to raise_error(SystemExit)
      expect(steps.grep(/^give my (?!ticket ).* to Catrox$/)).to eq(['give my stone.mortar to Catrox'])
      expect(messages.first).to eq('Could not put away Catrox ticket. Stopping repair.')
      expect(messages.last).to eq('Once that is sorted out, run ;repair force to finish repairing and collect any tickets.')
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    # Review of #8304 (mrhoribu): a stop whose ticket collection stopped too
    # printed only the second problem, so what first went wrong was lost.
    it 'names the first problem too when collecting the tickets after it stops as well' do
      allow(DRCI).to receive(:stow_item?) do |item|
        step("stow #{item}")
        false
      end
      game['give my ticket to Catrox'] = ["That's not ready yet"] * 41

      expect { run_repair }.to raise_error(SystemExit)
      # The last check collects the ticket the 20 minutes left out, once the
      # repairer has it ready, before the stop is reported.
      expect(messages.first).to eq('*** Still carrying Catrox tickets: collecting them before the run ends. ***')
      expect(at_repairer['Catrox']).to be_empty
      expect(messages).to include('Could not put away Catrox ticket. Your Catrox ticket was still not ready after 20 minutes. Stopping repair.')
      expect(messages.count { |line| line.end_with?('Stopping repair.') }).to eq(1)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    # Lich passes a quoted "iron bracer" as one word. Unquoted in the hint, it
    # would come back as two words, each looked up on its own.
    it 'quotes an item of more than one word in the command it says to run' do
      settings.outfitting_tools = ['iron bracer']
      carried << 'iron bracer'
      allow(DRCT).to receive(:walk_to) do |room|
        step("walk to #{room}")
        false
      end

      expect { run_repair('"iron bracer"') }.to raise_error(SystemExit)
      expect(messages).to eq(['Could not walk to Catrox (room 19093); not handed in: iron bracer. Stopping repair.',
                              'Once that is sorted out, run ;repair "iron bracer" force to finish repairing and collect any tickets.'])
      expect(ArgParserModel.script_vars('"iron bracer" force').drop(1)).to eq(['iron bracer', 'force'])
    end

    # is_leather no longer splits the gear: every repairer repairs every item.
    it "hands a leather-flagged item to the town's first repairer like the rest (Therenborough: Dagul)" do
      shield.skip_repair = false
      shield.leather = true
      settings.hometown = 'Therenborough'

      expect { run_repair }.not_to raise_error
      expect(steps.grep(/^walk to/).uniq).to eq(['walk to 12218'])
      expect(steps.grep(/^give my (?!ticket ).* to /)).to eq(['give my stone.mortar to Dagul', 'give my mail.hauberk to Dagul', 'give my target.shield to Dagul'])
    end
  end

  # Another script can walk you away from the repairer in the middle of a run.
  # Logged 2026-12-30: ;repair was started while a t2 farm block ran; the
  # block's restock walked the character from Verrys back to its safe room and
  # then out to its hunting zone, and ;repair went on taking gear off and
  # sending "give my greatsword to Verrys" there, each a 15-second timeout,
  # its armour still at the repairer. Each give now first checks that you are
  # in the repairer's room with the repairer there, walking back when you are not.
  describe 'with the repairer before each give' do
    include_context 'a ;repair run'

    # After the first ticket is stowed, another script walks you to room 2071.
    def walked_away_after_first_ticket
      moved = false
      allow(DRCI).to receive(:stow_item?) do |item|
        step("stow #{item}")
        $right_hand = nil
        unless moved
          moved = true
          location[:room] = 2071
        end
        true
      end
    end

    it 'walks back to the repairer before the next item comes off, then repairs the rest' do
      walked_away_after_first_ticket

      expect { run_repair }.not_to raise_error
      first_ticket = steps.index('stow ticket')
      expect(steps[first_ticket + 1, 3]).to eq(['walk to 19093', 'get mail hauberk', 'give my mail.hauberk to Catrox'])
      expect(steps.count('give my ticket to Catrox')).to eq(2)
      expect(at_repairer['Catrox']).to be_empty
      expect(messages).to include('*** Not with Catrox (room 19093): walking back before handing anything in. ***')
    end

    it 'stops before taking the next item off when it cannot stay with the repairer' do
      walked_away_after_first_ticket
      walks = 0
      allow(DRCT).to receive(:walk_to) do |room|
        step("walk to #{room}")
        # Only the first walk ends with the repairer: something keeps moving
        # you, a hunt that drew its weapon.
        if (walks += 1) == 1
          location[:room] = room
        else
          $left_hand = 'steel scimitar'
        end
        true
      end

      expect { run_repair }.to raise_error(SystemExit)
      expect($left_hand).to eq('steel scimitar')
      expect(steps).not_to include('get mail hauberk')
      expect(steps.grep(/\Agive my mail/)).to be_empty
      # The hand-in walks back WALK_BACKS times. Something keeps moving you,
      # so the last check only looks for the mortar's ticket: it walks back no
      # more, puts nothing away and changes no gear.
      expect(steps.count('walk to 19093')).to eq(1 + Repair::WALK_BACKS)
      expect(steps.drop_while { |step| step != 'stow ticket' }.drop(1))
        .to eq(['walk to 19093', 'walk to 19093', 'time', 'look at my first Catrox ticket'])
      expect(steps).not_to include('give my ticket to Catrox')
      expect(messages).to include('Could not stay with Catrox in room 19093 (now in room 2071); another script may be ' \
                                  'walking you elsewhere. Nothing more was handed in. Stopping repair.')
    end

    # DRRoom.npcs keeps the last word of a bold name, so a repairer whose
    # room text reads like "Unspiek the smith" is listed as "smith". Being in
    # the room is the check, so such a run still hands everything in.
    it 'hands in in the repairer\'s room whatever names the room lists' do
      allow(DRRoom).to receive(:npcs).and_return(['smith'])

      expect { run_repair }.not_to raise_error
      expect(steps.count('give my ticket to Catrox')).to eq(2)
      expect(messages.grep(/Stopping repair/)).to be_empty
    end
  end

  # Before any shop run or pick_up ends, stopped or not, it checks that no
  # repairer's ticket is still carried and wears the standard set. Logged
  # 2026-12-30: the game went quiet for every session for one and a half to
  # three minutes; a ticket hand-in got no reply within 15 seconds and the run
  # stopped with three tickets in the pack, a hauberk and a shield among them,
  # and the character hunted without them.
  describe 'checks before it ends' do
    include_context 'a ;repair run'

    it 'waits for a quiet game, then collects every ticket before a stop on a ticket hand-in with no reply' do
      game['give my ticket to Catrox'] = ['']
      game['time'] = ['', '']

      expect { run_repair }.to raise_error(SystemExit)
      expect(at_repairer['Catrox']).to be_empty
      expect(steps.count('pause 15')).to eq(2)
      expect(steps.count('give my ticket to Catrox')).to eq(3)
      expect(steps.last(2)).to eq(['wear standard set', 'look at my first Catrox ticket'])
      expect(messages).to include('*** The game is not answering; waiting for it before checking the tickets. ***')
      expect(messages).to include('Could not hand in your Catrox ticket (holding Catrox ticket). Stopping repair.')
      expect(messages.grep(/\AStill carrying/)).to be_empty
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'puts away what came into both hands late, then collects the tickets, before a stop for no free hand' do
      allow(DRCM).to receive(:deposit_coins) do |keep, settings|
        step("deposit all but #{keep} copper in #{settings.hometown}")
        # The tools a stalled get brought back after its timeout.
        $right_hand = 'mixing stick'
        $left_hand = 'stone mortar'
      end
      game['get my Catrox ticket'] = ['You need a free hand to pick that up.']

      expect { run_repair }.to raise_error(SystemExit)
      expect(at_repairer['Catrox']).to be_empty
      check = steps.drop_while { |step| step != 'time' }
      expect(check.first(3)).to eq(['time', 'empty hands', 'get my Catrox ticket'])
      expect(messages).to include('No free hand to get your Catrox ticket (holding mixing stick and stone mortar). Stopping repair.')
      expect(messages.grep(/\AStill carrying/)).to be_empty
    end

    # Review of #8601 (item 2): a stop because something keeps moving you ends
    # the rounds; walking back again would fight it.
    it 'ends the rounds, without changing the gear, when a round cannot stay with the repairer' do
      game['give my ticket to Catrox'] = ['']
      walks = 0
      allow(DRCT).to receive(:walk_to) do |room|
        step("walk to #{room}")
        # The hand-ins' walks reach Catrox; from the last check's first walk
        # on, something keeps moving you.
        location[:room] = (walks += 1) <= 2 ? room : 2071
        true
      end

      expect { run_repair }.to raise_error(SystemExit)
      check = steps.drop(steps.index('time'))
      expect(check.count('walk to 19093')).to eq(1 + Repair::WALK_BACKS)
      expect(check).not_to include('wear standard set')
      expect(check.last).to eq('look at my first Catrox ticket')
      expect(messages).to include('*** Could not stay with Catrox in room 19093 (now in room 2071); another script may be walking you ' \
                                  'elsewhere. Nothing more was handed in. Leaving the tickets for later. ***')
      expect(messages).to include('Could not hand in your Catrox ticket (holding Catrox ticket). Stopping repair.')
    end

    it 'hands nothing more in, and leaves the tickets named, when the game never answers' do
      game['give my ticket to Catrox'] = ['']
      game['time'] = [''] * Repair::STALL_PROBES

      expect { run_repair }.to raise_error(SystemExit)
      expect(steps.count('time')).to eq(Repair::STALL_PROBES)
      expect(steps.count('give my ticket to Catrox')).to eq(1)
      expect(at_repairer['Catrox'].size).to eq(2)
      expect(messages).to include('*** The game did not answer for 10 minutes. ***')
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'does not collect the tickets of a drop_off, which keeps them' do
      walks = 0
      allow(DRCT).to receive(:walk_to) do |room|
        step("walk to #{room}")
        walked = (walks += 1) == 1
        location[:room] = room if walked
        walked
      end
      game['give Catrox'] = [%(Catrox mutters, "You will need more coin if I am to be repairing that!")]

      expect { run_repair('drop_off') }.to raise_error(SystemExit)
      expect(steps).not_to include('time')
      expect(steps.grep(/\Aget my Catrox ticket/)).to be_empty
    end

    it 'stops instead of finishing, and keeps the timer, when a ticket is still out after collecting' do
      allow(DRCI).to receive(:exists?) { |item| item == 'Catrox ticket' || carried.include?(item) }

      expect { run_repair }.to raise_error(SystemExit)
      expect(steps.count('time')).to eq(Repair::COLLECT_ROUNDS)
      expect(messages).to include('A ticket is still out after collecting. Stopping repair.')
      expect(steps).not_to include('sort auto head')
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end
  end

  # Which repairer the items go to: the town's first in base-town.yaml
  # `repairers`, or the first town_repairer name that repairs in the repair
  # town (the contract of lich-5's DRCT.town_repairer, which repair.lic
  # mirrors until a lich-5 release ships it).
  describe 'the repairer (town_repairer)' do
    include_context 'a ;repair run'

    def handed_to
      steps.grep(/^give my (?!ticket ).* to /).map { |command| command.split.last }.uniq
    end

    it "goes to Kamze in Langenfirth by default, the first of the town's repairers" do
      settings.hometown = 'Langenfirth'

      expect { run_repair }.not_to raise_error
      expect(steps.grep(/^walk to/).uniq).to eq(['walk to 12209'])
      expect(handed_to).to eq(['Kamze'])
      expect(messages).to be_empty
    end

    it 'goes to the repairer town_repairer names, whatever its letter case and spaces' do
      settings.hometown = 'Therenborough'
      settings.town_repairer = ' kamze '

      expect { run_repair }.not_to raise_error
      expect(steps.grep(/^walk to/).uniq).to eq(['walk to 12209'])
      expect(handed_to).to eq(['Kamze'])
      expect(messages).to be_empty
    end

    it 'takes the first name of a list that repairs in the repair town, passing over repairers of other towns quietly' do
      settings.hometown = 'Langenfirth'
      settings.town_repairer = %w[Catrox Dagul Kamze]

      expect { run_repair }.not_to raise_error
      expect(handed_to).to eq(['Dagul'])
      expect(messages).to be_empty
    end

    it "uses the town's first repairer when no name in town_repairer repairs there" do
      settings.town_repairer = 'Kamze'

      expect { run_repair }.not_to raise_error
      expect(steps).to eq(full_run_at_catrox)
      expect(messages).to be_empty
    end

    it 'names a town_repairer name that is no repairer in any town, and still uses a later name that is' do
      settings.hometown = 'Therenborough'
      settings.town_repairer = %w[Kamz Kamze]

      expect { run_repair }.not_to raise_error
      expect(handed_to).to eq(['Kamze'])
      expect(messages).to eq(['town_repairer Kamz is no repairer in base-town.yaml; using Kamze in Therenborough.'])
    end

    it 'names every such name, and uses the default when none matches' do
      settings.town_repairer = %w[Bob Kamz]

      expect { run_repair }.not_to raise_error
      expect(steps).to eq(full_run_at_catrox)
      expect(messages).to eq(['town_repairer Bob and Kamz are no repairers in base-town.yaml; using Catrox in Crossing.'])
    end

    it 'says town_repairer takes names when it is something else, and uses the default' do
      settings.town_repairer = { 'Therenborough' => 'Kamze' }

      expect { run_repair }.not_to raise_error
      expect(steps).to eq(full_run_at_catrox)
      expect(messages).to eq(['town_repairer takes a name or a list of names; using Catrox in Crossing.'])
    end

    it 'says nothing of a bad town_repairer on a run repair_timer skips (only the not-due line)' do
      UserVars.repair_timer_snap = Time.now - 3600
      settings.town_repairer = 'Bob'

      expect { run_repair }.to raise_error(SystemExit)
      expect(steps).to be_empty
      expect(messages).to eq(['Repair not due: last repair 60 min ago (repair_timer 180 min). Add force to repair now.'])
    end

    # A data/custom/base-town.yaml replaces the shipped file whole, so an older
    # copy still has the metal_repair / leather_repair keys.
    context 'with an older data/custom/base-town.yaml (metal_repair and leather_repair, no repairers)' do
      let(:town_data) do
        {
          'Langenfirth' => { 'currency' => 'Lirums', 'deposit' => { 'id' => 1 },
                             'leather_repair' => { 'id' => 12_209, 'name' => 'Kamze' }, 'metal_repair' => { 'id' => 12_218, 'name' => 'Dagul' } },
          'Shard'       => { 'currency' => 'Dokoras', 'deposit' => { 'id' => 2 }, 'leather_repair' => { 'id' => 19_270, 'name' => 'Ylono' } }
        }
      end

      it 'keeps the metal repairer first (Dagul in Langenfirth)' do
        settings.hometown = 'Langenfirth'

        expect { run_repair }.not_to raise_error
        expect(handed_to).to eq(['Dagul'])
      end

      it 'takes the leather repairer when the town has no metal one' do
        settings.hometown = 'Shard'

        expect { run_repair }.not_to raise_error
        expect(handed_to).to eq(['Ylono'])
      end

      it 'lists a repairer anchored under both old keys once, and takes repairers written as one entry' do
        reader = Repair.allocate
        ylono = { 'id' => 19_270, 'name' => 'Ylono' }

        expect(reader.town_repairers('metal_repair' => ylono, 'leather_repair' => ylono)).to eq([ylono])
        expect(reader.town_repairers('repairers' => ylono)).to eq([ylono])
        expect(reader.town_repairers('repairers' => [{ 'name' => 'Ylono' }, ylono, 'Ylono'])).to eq([ylono])
        expect(reader.town_repairers('repairers' => [], 'metal_repair' => ylono)).to eq([ylono])
        expect(reader.town_repairers(nil)).to eq([])
      end

      it 'still honours town_repairer among the two' do
        settings.hometown = 'Langenfirth'
        settings.town_repairer = 'Kamze'

        expect { run_repair }.not_to raise_error
        expect(handed_to).to eq(['Kamze'])
        expect(messages).to be_empty
      end
    end
  end

  # ;repair drop_off [words]: hand in only; the tickets are collected later
  # with pick_up.
  describe 'drop_off' do
    include_context 'a ;repair run'

    it 'hands the gear in, deposits, keeps the tickets, and remembers the town for pick_up' do
      expect { run_repair('drop_off') }.not_to raise_error

      expect(steps).to eq([
                            'wear standard set', 'empty hands',
                            'withdraw 20000 copper in Crossing',
                            'walk to 19093',
                            'get stone mortar', 'give my stone.mortar to Catrox', 'give Catrox', 'stow ticket',
                            'get mail hauberk', 'give my mail.hauberk to Catrox', 'give Catrox', 'stow ticket',
                            'deposit all but 3 copper in Crossing'
                          ])
      expect(UserVars.last_repair_town).to eq('Crossing')
    end

    it 'resets repair_timer at the end when it drops off the whole gear' do
      run_repair('drop_off')
      expect(snaps).to all(eq(last_repair))
      expect(UserVars.repair_timer_snap).to be_within(5).of(Time.now)
    end

    it 'hands in only the items named, and leaves repair_timer alone' do
      carried << 'mortar'

      run_repair('drop_off mortar')
      expect(steps.grep(/^give my /)).to eq(['give my mortar to Catrox'])
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'is held to repair_timer like the full run when no items are named, and says so' do
      UserVars.repair_timer_snap = Time.now - 3600

      expect { run_repair('drop_off') }.to raise_error(SystemExit)
      expect(steps).to be_empty
      expect(messages).to eq(["Last repair was 60 minutes ago, which is less than your repair_timer settings\n" \
                              'Currently set to repair only once every 180 minutes. Run with arg force_repair to repair anyways.'])
    end

    # A drop_off never collects, so its re-run hint names pick_up for the tickets.
    it 'keeps its tickets when it stops, and names drop_off to hand in the rest and pick_up to collect' do
      allow(DRCI).to receive(:stow_item?) { false }

      expect { run_repair('drop_off') }.to raise_error(SystemExit)
      expect(steps).not_to include('get my Catrox ticket')
      expect(messages.last).to eq('Once that is sorted out, run ;repair drop_off force to hand in the rest, and ;repair Crossing pick_up to collect the tickets.')
    end

    # Lich splits an unquoted "Leth Deriel" into two words, and Deriel names
    # nothing, so the hint quotes a town of more than one word.
    it 'quotes a town of more than one word in the pick_up it names' do
      settings.hometown = 'Leth Deriel'
      allow(DRCI).to receive(:stow_item?) { false }

      expect { run_repair('drop_off') }.to raise_error(SystemExit)
      expect(messages.last).to eq('Once that is sorted out, run ;repair drop_off force to hand in the rest, and ;repair "Leth Deriel" pick_up to collect the tickets.')
      expect(ArgParserModel.script_vars('"Leth Deriel" pick_up').drop(1)).to eq(['Leth Deriel', 'pick_up'])
    end
  end

  # ;repair pick_up: collect the tickets of the last drop_off.
  describe 'pick_up' do
    include_context 'a ;repair run'

    it 'goes to the repairer of the town of the last drop_off, collects every ticket, forgets the town, then sorts' do
      UserVars.last_repair_town = 'Shard'
      at_repairer['Ylono'].push('stone mortar', 'mail hauberk')

      expect { run_repair('pick_up') }.not_to raise_error

      expect(steps).to eq([
                            'empty hands',
                            'get my Ylono ticket', 'walk to 19270', 'give my ticket to Ylono', 'empty hands',
                            'get my Ylono ticket', 'walk to 19270', 'give my ticket to Ylono', 'empty hands',
                            'get my Ylono ticket',
                            'wear standard set',
                            'sort auto head'
                          ])
      expect(UserVars.last_repair_town).to be_nil
    end

    # A pick_up never reaches #repair, which releases invisibility before each
    # hand-in (review of #8292); the ticket hand-in releases it itself.
    it 'releases invisibility before handing a ticket in' do
      allow(DRC).to receive(:release_invisibility) { step('release invisibility') }
      at_repairer['Catrox'].push('stone mortar')

      run_repair('pick_up')
      expect(steps.index('release invisibility')).to be < steps.index('give my ticket to Catrox')
    end

    it 'stops, naming the repairer, when the walk to it fails with a ticket in hand' do
      at_repairer['Catrox'].push('stone mortar')
      allow(DRCT).to receive(:walk_to) do |room|
        step("walk to #{room}")
        false
      end

      expect { run_repair('pick_up') }.to raise_error(SystemExit)
      expect(steps).not_to include('give my ticket to Catrox')
      # The last check tries the walk again in each round before the stop.
      expect(steps.count('walk to 19093')).to eq(1 + Repair::COLLECT_ROUNDS)
      expect(messages).to include('Could not walk to Catrox (room 19093) to hand in your Catrox ticket. Stopping repair.')
    end

    it "goes to the hometown's repairer when no drop_off town is remembered, whatever repair_timer says" do
      UserVars.repair_timer_snap = Time.now
      at_repairer['Catrox'].push('stone mortar')

      run_repair('pick_up')
      expect(steps).to include('walk to 19093', 'give my ticket to Catrox')
    end

    # Tickets can sit with either repairer of a town that lists two (one
    # handed in by crossing-repair's leather/metal split, say).
    it 'collects at every repairer of the town that holds a ticket, and only those' do
      settings.hometown = 'Therenborough'
      at_repairer['Kamze'].push('target shield')

      run_repair('pick_up')
      expect(steps).to include('get my Kamze ticket', 'walk to 12209', 'give my ticket to Kamze')
      expect(steps.grep(/Dagul|12218/)).to be_empty
    end

    it 'says so, forgets the town and stops before walking anywhere when no ticket is carried' do
      UserVars.last_repair_town = 'Crossing'

      expect { run_repair('pick_up') }.to raise_error(SystemExit)
      expect(steps).to eq(['empty hands'])
      expect(messages).to eq(['No Catrox ticket to collect in Crossing.'])
      expect(UserVars.last_repair_town).to be_nil
    end

    # Bug B4 by another route: a pick_up in a town named on the command line
    # forgot the drop_off town, whose tickets it never collected.
    it 'remembers the drop_off town after collecting in another town named on the command line' do
      UserVars.last_repair_town = 'Crossing'
      at_repairer['Ylono'].push('stone mortar')

      expect { run_repair('shard pick_up') }.not_to raise_error
      expect(steps).to include('walk to 19270', 'give my ticket to Ylono')
      expect(UserVars.last_repair_town).to eq('Crossing')
    end

    it 'remembers the drop_off town when another town named on the command line holds no ticket' do
      UserVars.last_repair_town = 'Crossing'

      expect { run_repair('shard pick_up') }.to raise_error(SystemExit)
      expect(messages).to eq(['No Ylono ticket to collect in Shard.'])
      expect(UserVars.last_repair_town).to eq('Crossing')
    end

    it 'forgets the drop_off town when the town named on the command line is that town' do
      UserVars.last_repair_town = 'Crossing'
      at_repairer['Catrox'].push('stone mortar')

      expect { run_repair('cross pick_up') }.not_to raise_error
      expect(UserVars.last_repair_town).to be_nil
    end

    it 'waits 30 seconds and hands the ticket in again while the repairer says it is not ready' do
      at_repairer['Catrox'].push('stone mortar')
      game['give my ticket to Catrox'] = ["That's not ready yet"]

      run_repair('pick_up')
      expect(steps).to include('give my ticket to Catrox', 'pause 30', 'give my ticket to Catrox', 'empty hands')
    end

    # Bug B4: the town was forgotten before anything was collected, so a
    # stopped pick-up could not be resumed with a plain `;repair pick_up`.
    it 'remembers the town when it stops before every ticket is collected' do
      UserVars.last_repair_town = 'Shard'
      at_repairer['Ylono'].push('stone mortar')
      game['give my ticket to Ylono'] = ['Ylono shrugs.']

      expect { run_repair('pick_up') }.to raise_error(SystemExit)
      expect(UserVars.last_repair_town).to eq('Shard')
      expect(messages.last).to eq('Once that is sorted out, run ;repair pick_up force to finish repairing and collect any tickets.')
    end

    # Bug B5: a ticket the repairer did not take stayed in hand, was taken for
    # the repaired item and put away, and the next ticket was got: no end.
    it 'stops, naming the ticket, when the repairer does not take it' do
      at_repairer['Catrox'].push('stone mortar')
      game['give my ticket to Catrox'] = ['Catrox shrugs.']

      expect { run_repair('pick_up') }.to raise_error(SystemExit)
      # The last check hands the ticket in again before the stop, and this
      # time Catrox takes it: the mortar comes back.
      expect(steps.count('give my ticket to Catrox')).to eq(2)
      expect(at_repairer['Catrox']).to be_empty
      expect(messages).to include('Could not hand in your Catrox ticket (holding Catrox ticket). Stopping repair.')
      expect(messages.count { |line| line.end_with?('Stopping repair.') }).to eq(1)
    end

    # Bug A2: hands were never checked, so a bare GIVE could offer whatever
    # was stuck in hand instead of the ticket.
    it 'stops before walking or giving anything when its hands cannot be emptied' do
      at_repairer['Catrox'].push('stone mortar')
      $right_hand = 'grooved pestle'
      allow(equipment).to receive(:empty_hands) do
        step('empty hands')
        false
      end

      expect { run_repair('pick_up') }.to raise_error(SystemExit)
      expect(steps).to eq(['empty hands'])
      expect(messages.first).to eq('Could not put away grooved pestle before collecting. Stopping repair.')
    end

    # Ledger A1 (layer 07) for pick_up: a tool that is not gear, handed in by
    # `;repair forging drop_off`, goes back to the crafting container (or its
    # belt), not to the default STOW container empty_hands would use.
    it 'puts a returned tool back where the tool settings keep it' do
      settings.forging_tools = %w[hammer tongs]
      at_repairer['Catrox'].push('hammer')

      run_repair('pick_up')
      expect(steps).to eq([
                            'empty hands',
                            'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'put hammer in backpack',
                            'get my Catrox ticket',
                            'wear standard set',
                            'sort auto head'
                          ])
    end

    it 'puts back a tool a forging drop_off handed in, on the pick_up that follows' do
      settings.forging_tools = %w[hammer tongs]
      carried.push('hammer', 'tongs')

      run_repair('forging drop_off')
      steps.clear
      run_repair('pick_up')
      expect(steps).to include('put hammer in backpack', 'put tongs in backpack')
      expect(steps.count('empty hands')).to eq(1)
    end

    # The tools a drop_off handed in are at the repairer, where TAP cannot
    # find them, so pick_up does not look for the items named.
    it 'collects for a discipline named without looking for its tools, which are at the repairer' do
      settings.forging_tools = %w[hammer tongs]
      UserVars.last_repair_town = 'Crossing'
      at_repairer['Catrox'].push('hammer', 'tongs')

      expect { run_repair('forging pick_up') }.not_to raise_error
      expect(DRCI).not_to have_received(:exists?).with('hammer')
      expect(steps).to include('put hammer in backpack', 'put tongs in backpack')
    end

    # Review of #8292 (F2): the default profile splits engineering into
    # carving/shaping/tinkering lists, so engineering_tools is unset, and the
    # empty list ended the run before any ticket was looked for.
    it 'collects for a discipline named that has no tools set' do
      UserVars.last_repair_town = 'Crossing'
      at_repairer['Catrox'].push('carving knife')

      expect { run_repair('engineering pick_up') }.not_to raise_error
      expect(steps).to include('give my ticket to Catrox')
      expect(at_repairer['Catrox']).to be_empty
      expect($right_hand).to be_nil
      expect(messages).not_to include(/No engineering_tools/)
    end

    # Bug A5: the ticket LOOK was repeated every 30 s with no end, and no reply
    # counted as not ready.
    it 'stops after 40 waits (20 minutes) when the ticket is still not ready, keeping the town' do
      UserVars.last_repair_town = 'Crossing'
      at_repairer['Catrox'].push('stone mortar')
      game['give my ticket to Catrox'] = ["That's not ready yet"] * 41

      expect { run_repair('pick_up') }.to raise_error(SystemExit)
      # The last check hands the ticket in again, and it is ready by then.
      expect(steps.count('pause 30')).to eq(40)
      expect(steps.count('give my ticket to Catrox')).to eq(42)
      expect(at_repairer['Catrox']).to be_empty
      expect(messages).to include('Your Catrox ticket was still not ready after 20 minutes. Stopping repair.')
      expect(UserVars.last_repair_town).to eq('Crossing')
    end
  end

  # ;repair self_repair [words]: wire brush and oil, where the character
  # stands, with no repairer.
  describe 'self_repair' do
    context 'from the command line' do
      include_context 'a ;repair run'

      before do
        settings.forging_tools = ['hammer']
        carried << 'hammer'
        game['rub my hammer with my wire brush'] = ['Roundtime', 'not damaged enough']
        game['pour my oil on my hammer'] = ['Roundtime']
      end

      it 'brushes and oils each tool until it is not damaged enough, without going to the repairer' do
        expect { run_repair('forging self_repair') }.not_to raise_error

        expect(steps).to eq([
                              'empty hands',
                              'withdraw 20000 copper in Crossing', 'walk to 1', 'check oil', 'check wire brush',
                              'get hammer from backpack',
                              'get wire brush from backpack', 'rub my hammer with my wire brush', 'put wire brush in backpack',
                              'get oil from backpack', 'pour my oil on my hammer', 'put oil in backpack',
                              'get wire brush from backpack', 'rub my hammer with my wire brush', 'put wire brush in backpack',
                              'put hammer in backpack'
                            ])
      end

      # base.yaml's default tome_settings lists repair as a passive script,
      # so tome may get its tome out with a free hand during a run. self_repair
      # needs both hands for the tool and the brush or oil: tome waits.
      context 'while tome is running' do
        before do
          $running_scripts << 'tome'
          allow_any_instance_of(Repair).to receive(:pause_script) { |_repair, name| step("pause #{name}") }
          allow_any_instance_of(Repair).to receive(:unpause_script) { |_repair, name| step("unpause #{name}") }
        end

        after { $running_scripts.delete('tome') }

        it 'pauses tome before it takes anything in hand, and unpauses it at the end' do
          expect { run_repair('forging self_repair') }.not_to raise_error
          expect(steps.first).to eq('pause tome')
          expect(steps.last).to eq('unpause tome')
        end

        it 'unpauses tome when the run stops partway' do
          game['rub my hammer with my wire brush'] = ['You cannot do that while engaged!']

          expect { run_repair('forging self_repair') }.to raise_error(SystemExit)
          expect(steps).to include('pause tome')
          expect(steps.last).to eq('unpause tome')
        end

        # Script.running? is true for a paused script too: a tome the player
        # paused (;pause tome) is left paused, not unpaused at the end.
        it 'leaves a tome the player had already paused alone' do
          $paused_scripts << 'tome'

          expect { run_repair('forging self_repair') }.not_to raise_error
          expect(steps.grep(/pause tome/)).to be_empty
        ensure
          $paused_scripts.delete('tome')
        end

        it 'leaves tome studying through a run at the repairer' do
          carried << 'mortar'

          expect { run_repair('mortar') }.not_to raise_error
          expect(steps).not_to include('pause tome')
        end
      end

      it 'does not pause or unpause tome when tome is not running' do
        allow_any_instance_of(Repair).to receive(:pause_script) { |_repair, name| step("pause #{name}") }
        allow_any_instance_of(Repair).to receive(:unpause_script) { |_repair, name| step("unpause #{name}") }

        run_repair('forging self_repair')
        expect(steps.grep(/pause tome/)).to be_empty
      end

      it 'does not remember a town for pick_up' do
        run_repair('forging self_repair')
        expect(UserVars.last_repair_town).to be_nil
      end

      # The finisher in base-crafting.yaml sells the oil and wire brushes;
      # without one the run would walk to no room.
      it 'stops before doing anything in a town with no blacksmithing finisher' do
        expect { run_repair('forging self_repair shard') }.to raise_error(SystemExit)
        expect(steps).to be_empty
        expect(messages).to eq(['No blacksmithing finisher for Shard in base-crafting.yaml, where self_repair buys its oil and wire brushes. Name another town.'])
      end

      it 'resets repair_timer at the end when it repairs the whole gear' do
        game['rub my stone mortar with my wire brush'] = ['not damaged enough']
        game['rub my mail hauberk with my wire brush'] = ['not damaged enough']

        expect { run_repair('self_repair') }.not_to raise_error
        expect(snaps).to all(eq(last_repair))
        expect(UserVars.repair_timer_snap).to be_within(5).of(Time.now)
      end
    end

    context 'one item' do
      let(:replies) { [] }
      let(:commands) { [] }

      before(:each) do
        repair.instance_variable_set(:@bag, 'backpack')
        repair.instance_variable_set(:@bag_items, [])
        # base-crafting.yaml blacksmithing entries carry these keys
        repair.instance_variable_set(:@craft_data, { 'finisher-room' => 8_775, 'finisher-number' => 7 })
        allow(DRC).to receive(:message)
        allow(DRCI).to receive(:get_item)
        allow(DRCI).to receive(:put_away_item?).and_return(true)
        allow(DRCC).to receive(:check_consumables)
        allow(repair).to receive(:smart_stow_gear)
        allow(repair).to receive(:set_immune)
        # One reply per command, in order; a guard turns an endless loop into a failure.
        allow(DRC).to receive(:bput) do |command, *_patterns|
          commands << command
          raise 'self_repair still sending commands after 100' if commands.size > 100

          replies.shift || ''
        end
      end

      it 'stops with the item stowed once the game says it is not damaged enough' do
        replies.push('Roundtime', 'Roundtime', 'not damaged enough')
        repair.self_repair('hammer')
        expect(commands).to eq(['rub my hammer with my wire brush', 'pour my oil on my hammer', 'rub my hammer with my wire brush'])
        expect(repair).to have_received(:smart_stow_gear).with('hammer')
      end

      # Bug B2: the 'Pour what' branch read an undefined local `info`.
      it "fetches more oil from the town's finisher on 'Pour what' and pours it" do
        replies.push('Roundtime', 'Pour what', 'Roundtime', 'not damaged enough')
        repair.self_repair('hammer')
        expect(DRCC).to have_received(:check_consumables).with('oil', 8_775, 7, 'backpack', [], nil)
        expect(commands).to eq(['rub my hammer with my wire brush', 'pour my oil on my hammer', 'pour my oil on my hammer', 'rub my hammer with my wire brush'])
      end

      # Bug B3: DRC.bput returns '' when no pattern matches before its timeout,
      # which no branch handled, so the loop repeated forever.
      it 'gives up on the item with a message when a command gets no reply it knows' do
        repair.self_repair('hammer')
        expect(commands).to eq(['rub my hammer with my wire brush'])
        expect(DRC).to have_received(:message).with('No reply to: rub my hammer with my wire brush. Moving to the next item.')
        expect(DRCI).to have_received(:put_away_item?).with('wire brush', 'backpack')
        expect(repair).to have_received(:smart_stow_gear).with('hammer')
      end

      it 'gives up on the item with a message after 20 brush-and-oil passes' do
        replies.concat(['Roundtime'] * 100)
        repair.self_repair('hammer')
        expect(commands.size).to eq(40)
        expect(DRC).to have_received(:message).with('hammer is still not repaired after 20 passes. Moving to the next item.')
        expect(repair).to have_received(:smart_stow_gear).with('hammer')
      end
    end

    describe 'immunity after Proper Forging Tool Care' do
      # Bug B7: the script never set up UserVars.immune_list (only lich-5's
      # DRCC.repair_own_tools does), so is_immune? crashed outside Lich and, in
      # Lich (where nil answers every method), immunity was never stored for a
      # character without that list.
      it 'reports no immunity when no list exists yet' do
        expect(repair.is_immune?('hammer')).to be false
      end

      it 'records the item for about two hours when its own flag fired' do
        Flags['repair-proper-repair'] = true
        repair.set_immune('hammer')
        expect(UserVars.immune_list['hammer']).to be_within(5).of(Time.now + 7000)
        expect(repair.is_immune?('hammer')).to be true
        expect(Flags['repair-proper-repair']).to be false
      end

      it 'drops expired entries and keeps current ones' do
        UserVars.immune_list = { 'hammer' => Time.now - 10, 'tongs' => Time.now + 600 }
        expect(repair.is_immune?('hammer')).to be false
        expect(repair.is_immune?('tongs')).to be true
        expect(UserVars.immune_list.keys).to eq(['tongs'])
      end

      # Bug A7: workorders and mining-buddy set 'proper-repair' for their own
      # repairs; this script must read only its own flag.
      it "ignores the 'proper-repair' flag other scripts use" do
        Flags['proper-repair'] = true
        repair.set_immune('hammer')
        expect(repair.is_immune?('hammer')).to be false
        expect(Flags['proper-repair']).to be true
      end

      # Any run reads the list, a shop run too: it then finds no ticket to
      # collect and stops there.
      context 'from the command line' do
        include_context 'a ;repair run'

        it 'skips an item that is still immune, and says so when nothing is left' do
          settings.forging_tools = ['hammer']
          UserVars.immune_list = { 'hammer' => Time.now + 600 }

          expect { run_repair('forging') }.to raise_error(SystemExit)
          expect(messages).to include('All items queued for repair remain immune to damage, exiting')
          expect(steps.grep(/hammer/)).to be_empty
        end
      end
    end
  end

  # ;repair <discipline>: the tools in <discipline>_tools.
  describe 'disciplines' do
    context 'with the default forging_tools' do
      include_context 'a ;repair run'

      # Issue #8309: base.yaml's forging_tools entries are the short forms 'tong'
      # and 'bellow'. The hand-in gets each by its entry; its ticket brings back
      # 'steel tongs' and 'bellows', which used to match no entry, so the run
      # stopped with the tongs in hand.
      it 'puts back the tongs and bellows a forging run hands in with the default forging_tools' do
        settings.forging_tools = ['bellow', 'diagonal-peen hammer', 'shovel', 'tong']
        carried.push('bellow', 'tong')
        missing.push('diagonal-peen hammer', 'shovel')
        hand_names.merge!('tong' => 'steel tongs', 'bellow' => 'bellows')

        expect { run_repair('forging') }.not_to raise_error
        expect(steps).to include('put bellow in backpack', 'put tong in backpack')
        expect(messages).not_to include(/Stopping repair/)
      end
    end

    context 'from the command line' do
      include_context 'a ;repair run'

      before do
        settings.forging_tools = %w[hammer tongs]
        carried.push('hammer', 'tongs')
      end

      # Review of #8601 (item 1): a hand-in whose reply comes after it timed
      # out brings its item back late. The game takes the ticket and puts the
      # item in hand once it answers again (the last check's TIME here).
      def late_first_hand_in
        game['give my ticket to Catrox'] = ['']
        late = true
        allow(DRC).to receive(:bput) do |command, *patterns|
          step(command)
          if command == 'time' && late
            late = false
            $right_hand = at_repairer['Catrox'].shift
          end
          answer(command, patterns)
        end
      end

      it 'puts an item that came back late from the last ticket where it goes, not left in hand' do
        late_first_hand_in

        expect { run_repair('hammer') }.to raise_error(SystemExit)
        expect(at_repairer['Catrox']).to be_empty
        expect(steps.drop(steps.index('time'))).to eq(['time', 'put hammer in backpack', 'wear standard set', 'look at my first Catrox ticket'])
        expect($right_hand).to be_nil
      end

      it 'puts an item that came back late, with a ticket still out, where an on-time one goes' do
        late_first_hand_in

        expect { run_repair('forging') }.to raise_error(SystemExit)
        expect(at_repairer['Catrox']).to be_empty
        check = steps.drop(steps.index('time'))
        expect(check.first(2)).to eq(['time', 'put hammer in backpack'])
        expect(check).to include('put tongs in backpack')
        expect(check).not_to include('empty hands')
      end

      # Review of #8293 (F3): the printed re-run looked for the tools, which were
      # at the repairer, and ended with "Nothing to repair"; the stop now names
      # the pick_up, and that pick_up collects them.
      it 'collects the tickets before it ends when getting a ticket gets no answer, and names no pick_up then' do
        game['get my Catrox ticket'] = ['']

        expect { run_repair('forging') }.to raise_error(SystemExit)
        expect(steps.count('give my ticket to Catrox')).to eq(2)
        expect(steps).to include('put hammer in backpack', 'put tongs in backpack')
        expect(at_repairer['Catrox']).to be_empty
        expect(messages).to eq(['*** Still carrying Catrox tickets: collecting them before the run ends. ***',
                                'No response getting your Catrox ticket. Stopping repair.',
                                'Once that is sorted out, run ;repair forging force to finish repairing and collect any tickets.'])
      end

      it 'still names the pick_up when a ticket is left after the last check' do
        game['get my Catrox ticket'] = [''] * 10

        expect { run_repair('forging') }.to raise_error(SystemExit)
        expect(at_repairer['Catrox']).not_to be_empty
        expect(messages.last).to eq('Once that is sorted out, run ;repair forging force to repair what is still on you, and ;repair Crossing pick_up to collect the tickets.')
      end

      it 'names the pick_up too when the walk back from the bank fails after a tool was handed in' do
        game['give Catrox'] = [nil, %(Catrox mutters, "You will need more coin if I am to be repairing that!")]
        walks = 0
        allow(DRCT).to receive(:walk_to) do |room|
          step("walk to #{room}")
          walked = (walks += 1) == 1
          location[:room] = room if walked
          walked
        end

        expect { run_repair('forging') }.to raise_error(SystemExit)
        expect(at_repairer['Catrox']).to eq(['hammer'])
        # The last check tries the walk to Catrox in each round, then puts
        # away the ticket the last failed walk left in hand, looks once more,
        # and wears the set.
        expect(steps.count('walk to 19093')).to eq(2 + Repair::COLLECT_ROUNDS)
        expect(steps.index('put tongs in backpack')).to be < steps.index('time')
        expect(steps.last(4)).to eq(['time', 'return held gear', 'wear standard set', 'look at my first Catrox ticket'])
        expect($right_hand).to be_nil
        expect(messages.last).to eq('Once that is sorted out, run ;repair forging force to repair what is still on you, and ;repair Crossing pick_up to collect the tickets.')
      end

      it 'hands in the tools of the discipline from the crafting container, collects them, and puts them back there' do
        expect { run_repair('forging') }.not_to raise_error

        expect(steps).to eq([
                              'wear standard set', 'empty hands',
                              'withdraw 20000 copper in Crossing',
                              'walk to 19093',
                              'get hammer from backpack', 'give my hammer to Catrox', 'give Catrox', 'stow ticket',
                              'get tongs from backpack', 'give my tongs to Catrox', 'give Catrox', 'stow ticket',
                              'deposit all but 3 copper in Crossing',
                              'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'put hammer in backpack',
                              'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'put tongs in backpack',
                              'get my Catrox ticket',
                              'wear standard set',
                              'sort auto head'
                            ])
      end

      it 'ignores repair_timer, and leaves it alone' do
        UserVars.repair_timer_snap = snap = Time.now - 60

        expect { run_repair('forging') }.not_to raise_error
        expect(steps).to include('give my hammer to Catrox')
        expect(UserVars.repair_timer_snap).to eq(snap)
      end

      # Ledger D1: the tools are looked for before the run banks or walks.
      it 'skips a tool TAP does not find before it banks or walks, and hands in the rest' do
        carried.delete('tongs')

        expect { run_repair('forging') }.not_to raise_error
        expect(steps).not_to include('get tongs from backpack')
        expect(steps.grep(/^give my (?!ticket ).* to Catrox$/)).to eq(['give my hammer to Catrox'])
        expect(messages).to eq(['Missing tongs, skipping', 'Missing listed gear item: tongs'])
      end

      # The crafting container is an eddy portal: as for gear kept there, the
      # tools are not TAPped and the hand-in gets them from it as before.
      it 'does not TAP the tools when the crafting container is an eddy portal, and gets them from it as before' do
        settings.crafting_container = 'portal'
        carried.clear

        expect { run_repair('forging') }.not_to raise_error
        expect(DRCI).not_to have_received(:exists?).with('hammer')
        expect(DRCI).not_to have_received(:exists?).with('tongs')
        expect(steps).to include('get hammer from portal', 'give my hammer to Catrox', 'get tongs from portal', 'give my tongs to Catrox')
      end

      it 'looks for the tools on drop_off too, before it banks' do
        carried.clear

        expect { run_repair('forging drop_off') }.to raise_error(SystemExit)
        expect(steps).to be_empty
        expect(UserVars.last_repair_town).to be_nil
      end
    end

    describe 'the items for the words given' do
      before(:each) do
        repair.instance_variable_set(:@disciplines, disciplines)
        allow(DRC).to receive(:message)
      end

      it "queues a discipline's tools and keeps the other words as item names" do
        repair.instance_variable_set(:@settings, OpenStruct.new(forging_tools: %w[hammer tongs]))
        expect(repair.build_list(%w[forging shield])).to eq(%w[hammer tongs shield])
      end

      # Bug B8: an unset <discipline>_tools put nil in the list, which became
      # "Missing , skipping".
      it 'says so and queues nothing for a discipline with no tools set' do
        repair.instance_variable_set(:@settings, OpenStruct.new(forging_tools: %w[hammer tongs]))
        expect(repair.build_list(%w[carving forging])).to eq(%w[hammer tongs])
        expect(DRC).to have_received(:message).with('No carving_tools in your settings, skipping carving.')
      end
    end

    describe 'the belts and toolsets read from the settings' do
      before(:each) { repair.instance_variable_set(:@disciplines, disciplines) }

      # Issue #1420: carving_belt/shaping_belt/tinkering_belt are new and usually
      # unset, so @settings.send('carving_belt') is nil. The list must exclude
      # those nils or smart_get_gear/smart_stow_gear crash on belt["items"].
      it 'excludes disciplines whose belt is unset (nil), leaving no nil holes' do
        repair.instance_variable_set(:@settings, OpenStruct.new(
                                                   forging_belt: { 'name' => 'forging belt', 'items' => ['hammer'] },
                                                   engineering_belt: { 'name' => 'engineering belt', 'items' => ['shaper'] }
                                                 ))
        toolbelts, = repair.build_tool_lists
        expect(toolbelts).not_to include(nil)
        expect(toolbelts).to contain_exactly(
          { 'name' => 'forging belt', 'items' => ['hammer'] },
          { 'name' => 'engineering belt', 'items' => ['shaper'] }
        )
      end

      it 'excludes disciplines whose tools are unset (nil)' do
        repair.instance_variable_set(:@settings, OpenStruct.new(
                                                   forging_tools: %w[hammer tongs]
                                                 ))
        _, toolsets = repair.build_tool_lists
        expect(toolsets).not_to include(nil)
        expect(toolsets).to eq([%w[hammer tongs]])
      end

      it 'includes a configured sub-discipline belt (carving_belt)' do
        carving = { 'name' => 'carving belt', 'items' => ['rasp'] }
        engineering = { 'name' => 'engineering belt', 'items' => ['shaper'] }
        repair.instance_variable_set(:@settings, OpenStruct.new(carving_belt: carving, engineering_belt: engineering))
        toolbelts, = repair.build_tool_lists
        expect(toolbelts).to contain_exactly(carving, engineering)
      end

      it 'returns two empty lists when nothing is configured' do
        repair.instance_variable_set(:@settings, OpenStruct.new)
        expect(repair.build_tool_lists).to eq([[], []])
      end
    end
  end

  # ;repair <item> ...: the items named, by belt, toolset, gear or a plain GET.
  # mining-buddy and forestry-buddy run ;repair "<implement>" (issue #8308):
  # mining_implement and lumber_implement are items the settings name, kept
  # where those scripts keep them.
  describe 'gathering implements' do
    include_context 'a ;repair run'

    before do
      allow(DRCC).to receive(:get_crafting_item) do |name, bag, _bag_items, belt, skip_exit|
        step("get #{name} from #{belt ? belt['name'] : bag}#{' (skip_exit)' if skip_exit}")
        $right_hand = name
        true
      end
      allow(DRCC).to receive(:stow_crafting_item) do |name, bag, belt|
        step("put #{name} on #{belt ? belt['name'] : bag}")
        $right_hand = nil
        true
      end
    end

    it 'repairs mining_implement as mining-buddy keeps it: from the crafting container and back' do
      settings.mining_implement = 'steel pickaxe'
      carried << 'steel pickaxe'

      expect { run_repair('"steel pickaxe"') }.not_to raise_error

      expect(steps).to eq([
                            'wear standard set', 'empty hands',
                            'withdraw 20000 copper in Crossing',
                            'walk to 19093',
                            'get steel pickaxe from backpack (skip_exit)', 'give my steel pickaxe to Catrox', 'give Catrox', 'stow ticket',
                            'deposit all but 3 copper in Crossing',
                            'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'put steel pickaxe on backpack',
                            'get my Catrox ticket',
                            'wear standard set',
                            'sort auto head'
                          ])
      expect(messages).to be_empty
    end

    it 'puts mining_implement back on forging_belt when the belt lists it' do
      settings.mining_implement = 'pickaxe'
      settings.forging_belt = { 'name' => 'forging belt', 'items' => ['pickaxe'] }

      expect { run_repair('pickaxe') }.not_to raise_error
      expect(steps).to include('get pickaxe from forging belt (skip_exit)', 'put pickaxe on forging belt')
    end

    it 'puts back mining_implement by its setting when the ticket brings it back under a longer name' do
      settings.mining_implement = 'pickaxe'
      carried << 'pickaxe'
      allow(DRCC).to receive(:get_crafting_item) do |name, *_rest|
        step("get #{name}")
        $right_hand = 'steel pickaxe'
        true
      end

      expect { run_repair('pickaxe') }.not_to raise_error
      expect(steps).to include('give my ticket to Catrox', 'put pickaxe on backpack')
      expect(messages).not_to include(/Stopping repair/)
    end

    it 'repairs lumber_implement as forestry-buddy keeps it: a plain GET, then STOW' do
      settings.lumber_implement = 'axe'
      carried << 'axe'
      hand_names['axe'] = 'steel axe'

      expect { run_repair('axe') }.not_to raise_error
      expect(steps).to include('get axe', 'give my axe to Catrox', 'give my ticket to Catrox', 'stow axe')
      expect(messages).not_to include(/Stopping repair/)
    end

    it 'takes a lumber_implement that is gear through EquipmentManager, as chop-wood wields it' do
      settings.lumber_implement = 'mortar'
      carried << 'mortar'

      expect { run_repair('mortar') }.not_to raise_error
      expect(steps).to include('get stone mortar', 'return held gear')
      expect(steps).not_to include('get mortar', 'stow mortar')
    end

    it 'still stops on a word no setting names, with no implement set' do
      expect { run_repair('pickaxe') }.to raise_error(SystemExit)
      expect(steps).to be_empty
      expect(messages.first).to eq('Not a town or a settings file: pickaxe')
    end

    # Issue #8308, through ;repair: a walk that fails hands nothing in and
    # waits for no ticket; it stops, saying what was not handed in.
    it 'stops without a GIVE or a ticket wait when the walk to the repairer fails' do
      settings.mining_implement = 'shovel'
      carried << 'shovel'
      allow(DRCT).to receive(:walk_to) do |room|
        step("walk to #{room}")
        false
      end

      expect { run_repair('shovel') }.to raise_error(SystemExit)
      # One LOOK names the tickets still carried (none); no GIVE, no ticket got or handed in.
      expect(steps.grep(/^give|^get my .*ticket/)).to be_empty
      expect(messages.first).to eq('Could not walk to Catrox (room 19093); not handed in: shovel. Stopping repair.')
    end

    # Issue #8308, through ;repair: a hand-in that gives no ticket leaves the
    # implement on the character and polls no ticket.
    it 'puts the implement back and polls no ticket when the hand-in gives no ticket' do
      settings.mining_implement = 'shovel'
      carried << 'shovel'
      game['give my shovel to Catrox'] = ['']

      expect { run_repair('shovel') }.not_to raise_error
      expect(steps).to include('put shovel on backpack')
      expect(steps.count('get my Catrox ticket')).to eq(1)
      expect(steps).not_to include('give my ticket to Catrox')
    end
  end

  describe 'items' do
    context 'from the command line' do
      include_context 'a ;repair run'

      it 'hands in the gear named and returns it through EquipmentManager' do
        carried << 'mortar'

        expect { run_repair('mortar') }.not_to raise_error

        expect(steps).to eq([
                              'wear standard set', 'empty hands',
                              'withdraw 20000 copper in Crossing',
                              'walk to 19093',
                              'get stone mortar', 'give my mortar to Catrox', 'give Catrox', 'stow ticket',
                              'deposit all but 3 copper in Crossing',
                              'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'return held gear',
                              'get my Catrox ticket',
                              'wear standard set',
                              'sort auto head'
                            ])
      end

      it 'ignores repair_timer, and leaves it alone' do
        UserVars.repair_timer_snap = snap = Time.now - 60
        carried << 'mortar'

        run_repair('mortar')
        expect(steps).to include('give my mortar to Catrox')
        expect(UserVars.repair_timer_snap).to eq(snap)
      end

      it 'skips an item it cannot get, hands in the rest, and lists what was missing at the end' do
        settings.forging_tools = ['tongs']
        carried.push('tongs', 'mortar')
        missing << 'tongs'

        expect { run_repair('tongs mortar') }.not_to raise_error
        expect(steps.grep(/^give my (?!ticket ).* to Catrox$/)).to eq(['give my mortar to Catrox'])
        expect(messages).to eq(['Missing tongs, skipping', 'Missing listed gear item: tongs'])
      end

      # Ledger D1: every item named is looked for (DRCI.exists?: the inventory,
      # then TAP) before the run banks or walks. Gear the settings name but TAP
      # does not find is skipped there, not at the hand-in.
      it 'skips gear named that TAP does not find before it banks or walks, and hands in the rest' do
        carried << 'mortar'

        expect { run_repair('mortar hauberk') }.not_to raise_error
        expect(DRCI).to have_received(:exists?).with('hauberk')
        expect(steps).not_to include('get mail hauberk')
        expect(steps.grep(/^give my (?!ticket ).* to Catrox$/)).to eq(['give my mortar to Catrox'])
        expect(messages).to eq(['Missing hauberk, skipping', 'Missing listed gear item: hauberk'])
      end

      it 'stops before banking, walking or handing anything in when no item named is found' do
        expect { run_repair('mortar hauberk') }.to raise_error(SystemExit)
        expect(steps).to be_empty
        expect(messages).to eq(['Missing mortar, skipping', 'Missing hauberk, skipping',
                                'None of the items named was found on you. Nothing to repair.'])
      end

      it 'looks for each item only once' do
        settings.forging_tools = ['tongs']
        carried << 'tongs'

        expect { run_repair('tongs') }.not_to raise_error
        expect(DRCI).to have_received(:exists?).with('tongs').once
      end

      # Whether TAP finds a tool tied to a belt is not on file in any log, so
      # a belt tool is not TAPped: lich-5's belt get still reports one that is
      # missing, at the hand-in, as before.
      it 'does not TAP a tool tied to a belt, and gets it from the belt as before' do
        settings.forging_belt = { 'name' => 'forging belt', 'items' => ['hammer'] }
        allow(DRCC).to receive(:get_crafting_item) do |name, *_rest|
          step("untie #{name}")
          $right_hand = name
          true
        end
        allow(DRCC).to receive(:stow_crafting_item) do |name, *_rest|
          step("tie #{name}")
          $right_hand = nil
          true
        end

        expect { run_repair('hammer') }.not_to raise_error
        expect(DRCI).not_to have_received(:exists?).with('hammer')
        expect(steps).to include('untie hammer', 'give my hammer to Catrox', 'tie hammer')
      end

      # The same for a longer name that holds the belt entry: the hand-in
      # unties it by the name given and ties it back by the belt entry
      # (#smart_get_gear, #smart_stow_gear).
      it 'does not TAP a longer name that holds a belt entry, and gets it from the belt as before' do
        settings.forging_belt = { 'name' => 'forging belt', 'items' => ['hammer'] }
        allow(DRCC).to receive(:get_crafting_item) do |name, *_rest|
          step("untie #{name}")
          $right_hand = name
          true
        end
        allow(DRCC).to receive(:stow_crafting_item) do |name, *_rest|
          step("tie #{name}")
          $right_hand = nil
          true
        end

        expect { run_repair('"iron hammer"') }.not_to raise_error
        expect(DRCI).not_to have_received(:exists?).with('iron hammer')
        expect(steps).to include('untie iron hammer', 'give my iron hammer to Catrox', 'tie hammer')
      end

      # Gear with tie_to is untied by EquipmentManager at the hand-in
      # (lich-5 equipmanager.rb, get_item?). For the same reason as belt
      # tools it is not TAPped.
      it 'does not TAP gear tied to something, and gets it through EquipmentManager as before' do
        mortar.tie_to = 'harness'

        expect { run_repair('mortar') }.not_to raise_error
        expect(DRCI).not_to have_received(:exists?).with('mortar')
        expect(steps).to include('get stone mortar', 'give my mortar to Catrox', 'return held gear')
      end

      # Gear with transforms_to is made at the hand-in from its other form
      # (lich-5 equipmanager.rb, get_item?), so it is not on the character
      # under its own name for TAP to find.
      it 'does not TAP gear that transforms from another item, and gets it through EquipmentManager as before' do
        mortar.transforms_to = 'stone pestle'

        expect { run_repair('mortar') }.not_to raise_error
        expect(DRCI).not_to have_received(:exists?).with('mortar')
        expect(steps).to include('get stone mortar', 'give my mortar to Catrox', 'return held gear')
      end

      # lich-5 gets an item from an eddy portal only after a LOOK in the
      # portal (DRCI.get_item_unsafe, get_item_from_eddy_portal?); whether TAP
      # finds one is not on file, so gear kept in a portal is not TAPped.
      it 'does not TAP gear kept in an eddy portal, and gets it through EquipmentManager as before' do
        mortar.container = 'portal'

        expect { run_repair('mortar') }.not_to raise_error
        expect(DRCI).not_to have_received(:exists?).with('mortar')
        expect(steps).to include('get stone mortar', 'give my mortar to Catrox', 'return held gear')
      end
    end

    describe 'getting an item ready to hand in' do
      before(:each) do
        repair.instance_variable_set(:@bag, 'backpack')
        repair.instance_variable_set(:@bag_items, [])
        repair.instance_variable_set(:@toolset_list, [])
        allow(DRCC).to receive(:get_crafting_item)
      end

      it 'fetches a tool from the belt whose items include it' do
        belt = { 'name' => 'engineering belt', 'items' => ['shaper', 'carving knife'] }
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.smart_get_gear('shaper')
        expect(DRCC).to have_received(:get_crafting_item).with('shaper', 'backpack', [], belt, true)
      end

      it 'returns false for a nil gear_item without touching the belts' do
        repair.instance_variable_set(:@toolbelts_list, [])
        expect(repair.smart_get_gear(nil)).to be false
        expect(DRCC).not_to have_received(:get_crafting_item)
      end

      # End-to-end: a realistic config (only forging + engineering belts set) must
      # build a nil-free list and resolve a tool without a NoMethodError -- the
      # crash the #1420 nil-guard prevents.
      it 'resolves a tool end-to-end from a config with unset sub-belts, without crashing' do
        repair.instance_variable_set(:@disciplines, disciplines)
        repair.instance_variable_set(:@settings, OpenStruct.new(
                                                   forging_belt: { 'name' => 'forging belt', 'items' => ['hammer'] },
                                                   engineering_belt: { 'name' => 'engineering belt', 'items' => ['shaper'] }
                                                 ))
        toolbelts, toolsets = repair.build_tool_lists
        repair.instance_variable_set(:@toolbelts_list, toolbelts)
        repair.instance_variable_set(:@toolset_list, toolsets)
        expect { repair.smart_get_gear('shaper') }.not_to raise_error
        expect(DRCC).to have_received(:get_crafting_item).with('shaper', 'backpack', [], hash_including('name' => 'engineering belt'), true)
      end

      # A longer name than the belt entry (a full item name typed on the command
      # line) used to miss the belt and fall through to a bare GET.
      it 'finds the belt entry inside a longer item name and gets the tool by the name given' do
        belt = { 'name' => 'apron', 'items' => %w[bowl mortar] }
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', items: []))
        repair.smart_get_gear('purpleheart bowl')
        expect(DRCC).to have_received(:get_crafting_item).with('purpleheart bowl', 'backpack', [], belt, true)
      end

      it 'finds the toolset entry inside a longer item name and gets the tool from the crafting container' do
        repair.instance_variable_set(:@toolbelts_list, [])
        repair.instance_variable_set(:@toolset_list, [%w[bowl mortar]])
        repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        expect(repair.smart_get_gear('purpleheart bowl')).to be true
        expect(DRCI).to have_received(:get_item?).with('purpleheart bowl', 'backpack')
      end

      # lich-5's DRCC.get_crafting_item and stow_crafting_item put the name into
      # a regexp unescaped (common-crafting.rb, v5.25.1), so a name that is not
      # a valid regexp must not be handed to them even when it holds a belt entry.
      it 'does not hand a name lich-5 cannot match to the belt, and gets it plainly' do
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['rod'] }])
        repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        expect(repair.smart_get_gear('rod (blue')).to be true
        expect(DRCC).not_to have_received(:get_crafting_item)
        expect(DRCI).to have_received(:get_item?).with('rod (blue')
      end

      it 'does not hand a name lich-5 cannot match to a belt whose entry holds it' do
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['rod (blue)'] }])
        repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        expect(repair.smart_get_gear('rod (blue')).to be true
        expect(DRCC).not_to have_received(:get_crafting_item)
      end

      it 'gets worn gear whose name holds a belt entry from EquipmentManager, not from the belt' do
        hammer = OpenStruct.new(name: 'hammer', short_regex: /\blight.*\bhammer/i)
        equipmanager = double('EquipmentManager', items: [hammer], get_item?: true)
        repair.instance_variable_set(:@equipment_manager, equipmanager)
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['hammer'] }])
        repair.smart_get_gear('light hammer')
        expect(equipmanager).to have_received(:get_item?).with(hammer)
        expect(DRCC).not_to have_received(:get_crafting_item)
      end

      # Bug B9: the item name went into a regexp unescaped. A toolset that does
      # not name the item makes the name reach the toolset match.
      it 'takes an item name holding regexp characters as plain text' do
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['hammer'] }])
        repair.instance_variable_set(:@toolset_list, [%w[tongs]])
        repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        expect(repair.smart_get_gear('rod (blue')).to be true
        expect(DRCI).to have_received(:get_item?).with('rod (blue')
      end

      it 'does not read a dot in an item name as any character' do
        repair.instance_variable_set(:@toolbelts_list, [])
        repair.instance_variable_set(:@toolset_list, [%w[rodXblue]])
        repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        repair.smart_get_gear('rod.blue')
        expect(DRCI).to have_received(:get_item?).with('rod.blue')
        expect(DRCI).not_to have_received(:get_item?).with('rodXblue', 'backpack')
      end

      # The old first check: a short name a toolset entry holds gets that entry
      # from the crafting container, before the inside-name fallback.
      it 'gets the toolset entry that holds a shorter name from the crafting container' do
        repair.instance_variable_set(:@toolbelts_list, [])
        repair.instance_variable_set(:@toolset_list, [['carving knife']])
        repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', items: []))
        allow(DRCI).to receive(:get_item?).and_return(true)
        repair.smart_get_gear('knife')
        expect(DRCI).to have_received(:get_item?).with('carving knife', 'backpack')
      end
    end

    describe 'putting an item back' do
      before(:each) do
        repair.instance_variable_set(:@bag, 'backpack')
        repair.instance_variable_set(:@toolset_list, [])
        allow(DRCC).to receive(:stow_crafting_item)
      end

      it 'stows a tool into the belt whose items include it' do
        belt = { 'name' => 'forging belt', 'items' => %w[hammer tongs] }
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.smart_stow_gear('hammer')
        expect(DRCC).to have_received(:stow_crafting_item).with('hammer', 'backpack', belt)
      end

      it 'returns true for a nil gear_item without touching the belts' do
        repair.instance_variable_set(:@toolbelts_list, [])
        expect(repair.smart_stow_gear(nil)).to be true
        expect(DRCC).not_to have_received(:stow_crafting_item)
      end

      context 'with the full name the item has in hand' do
        # A logged hand name (see base-crafting.yaml repair_replies comments)
        let(:hand_name) { 'large purpleheart bowl edged with ivory' }
        let(:equipmanager) { double('EquipmentManager', items: [], return_held_gear: false) }

        before(:each) do
          repair.instance_variable_set(:@equipment_manager, equipmanager)
          allow(DRCI).to receive(:put_away_item?).and_return(true)
        end

        # Bug A1: the setting name was matched against the hand name the wrong
        # way round, so a repaired tool was left in hand.
        it 'ties it back to the belt whose entry the name holds, by that entry' do
          belt = { 'name' => 'apron', 'items' => %w[bowl mortar] }
          repair.instance_variable_set(:@toolbelts_list, [belt])
          repair.smart_stow_gear(hand_name)
          expect(DRCC).to have_received(:stow_crafting_item).with('bowl', 'backpack', belt)
          expect(equipmanager).not_to have_received(:return_held_gear)
        end

        it 'puts it in the crafting container when a toolset entry names it' do
          repair.instance_variable_set(:@toolbelts_list, [])
          repair.instance_variable_set(:@toolset_list, [%w[bowl mortar]])
          repair.smart_stow_gear(hand_name)
          expect(DRCI).to have_received(:put_away_item?).with('bowl', 'backpack')
          expect(equipmanager).not_to have_received(:return_held_gear)
        end

        # Issue #8309: base.yaml's forging_tools say 'tong' and 'bellow', the
        # short forms the game's parser takes for 'tongs' and 'bellows'. The
        # names a ticket brings back run on past them.
        context 'with the default forging_tools entries' do
          let(:forging_tools) { ['bellow', 'diagonal-peen hammer', 'shovel', 'tong'] }

          before(:each) do
            repair.instance_variable_set(:@toolset_list, [forging_tools])
          end

          it 'puts returned steel tongs and bellows in the crafting container, with no belt set' do
            repair.instance_variable_set(:@toolbelts_list, [])

            repair.smart_stow_gear('steel tongs')
            repair.smart_stow_gear('bellows')

            expect(DRCI).to have_received(:put_away_item?).with('tong', 'backpack')
            expect(DRCI).to have_received(:put_away_item?).with('bellow', 'backpack')
            expect(equipmanager).not_to have_received(:return_held_gear)
          end

          it 'ties them to a forging belt that lists them, ahead of the crafting container' do
            belt = { 'name' => 'forging belt', 'items' => %w[tong bellow] }
            repair.instance_variable_set(:@toolbelts_list, [belt])

            repair.smart_stow_gear('steel tongs')
            repair.smart_stow_gear('bellows')

            expect(DRCC).to have_received(:stow_crafting_item).with('tong', 'backpack', belt)
            expect(DRCC).to have_received(:stow_crafting_item).with('bellow', 'backpack', belt)
            expect(DRCI).not_to have_received(:put_away_item?)
          end

          it 'still puts a tool named in full by its own entry' do
            repair.instance_variable_set(:@toolbelts_list, [])

            repair.smart_stow_gear('diagonal-peen hammer')

            expect(DRCI).to have_received(:put_away_item?).with('diagonal-peen hammer', 'backpack')
          end

          # Review: the default alchemy_tools 'bowl' starts with 'bow'. A gear
          # bow (self_repair names gear by its noun) is gear, not the bowl.
          it "takes a shorter name a toolset entry starts with ('bow' of 'bowl') for the gear it names" do
            bow = OpenStruct.new(name: 'bow', short_regex: /\bbow/i)
            allow(equipmanager).to receive(:items).and_return([bow])
            allow(equipmanager).to receive(:get_item?).and_return(true)
            repair.instance_variable_set(:@toolbelts_list, [])
            repair.instance_variable_set(:@toolset_list, [%w[bowl mortar pestle]])
            allow(DRCI).to receive(:get_item?)

            repair.smart_get_gear('bow')
            repair.smart_stow_gear('bow')

            expect(equipmanager).to have_received(:get_item?).with(bow)
            expect(equipmanager).to have_received(:return_held_gear)
            expect(DRCI).not_to have_received(:get_item?)
            expect(DRCI).not_to have_received(:put_away_item?)
          end

          # The entry must start a word: 'tong' does not name a sarong or a
          # longtong, which go to the gear settings as before.
          it 'does not take an entry found inside a longer word' do
            repair.instance_variable_set(:@toolbelts_list, [])

            repair.smart_stow_gear('silk sarong')
            repair.smart_stow_gear('iron longtongs')

            expect(DRCI).not_to have_received(:put_away_item?)
            expect(equipmanager).to have_received(:return_held_gear).twice
          end
        end
      end

      it 'returns worn gear whose name holds a belt entry through EquipmentManager, not to the belt' do
        hammer = OpenStruct.new(name: 'hammer', short_regex: /\blight.*\bhammer/i)
        equipmanager = double('EquipmentManager', items: [hammer], return_held_gear: true)
        repair.instance_variable_set(:@equipment_manager, equipmanager)
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['hammer'] }])
        repair.smart_stow_gear('light hammer')
        expect(equipmanager).to have_received(:return_held_gear)
        expect(DRCC).not_to have_received(:stow_crafting_item)
      end

      it 'takes an item name holding regexp characters as plain text' do
        equipmanager = double('EquipmentManager', items: [], return_held_gear: true)
        repair.instance_variable_set(:@equipment_manager, equipmanager)
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['hammer'] }])
        repair.instance_variable_set(:@toolset_list, [%w[tongs]])
        expect { repair.smart_stow_gear('rod (blue') }.not_to raise_error
        expect(equipmanager).to have_received(:return_held_gear)
      end

      # The tie goes by the belt entry, which lich-5 can match; the name itself
      # (not a valid regexp) never reaches lich-5's unescaped belt match.
      it 'ties a name lich-5 cannot match back to its belt by the entry the name holds' do
        belt = { 'name' => 'forging belt', 'items' => ['rod'] }
        repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', items: []))
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.smart_stow_gear('rod (blue')
        expect(DRCC).to have_received(:stow_crafting_item).with('rod', 'backpack', belt)
      end

      it 'does not hand a name lich-5 cannot match to a belt whose entry holds it' do
        equipmanager = double('EquipmentManager', items: [], return_held_gear: true)
        repair.instance_variable_set(:@equipment_manager, equipmanager)
        repair.instance_variable_set(:@toolbelts_list, [{ 'name' => 'forging belt', 'items' => ['rod (blue)'] }])
        repair.smart_stow_gear('rod (blue')
        expect(DRCC).not_to have_received(:stow_crafting_item)
        expect(equipmanager).to have_received(:return_held_gear)
      end
    end

    # Bug A3: get_crafting_item was called without skip_exit, and lich-5
    # stops the script when it cannot get the tool unless skip_exit is true.
    describe 'a belt tool it cannot get' do
      let(:belt) { { 'name' => 'apron', 'items' => %w[bowl mortar] } }

      before(:each) do
        repair.instance_variable_set(:@toolbelts_list, [belt])
        repair.instance_variable_set(:@toolset_list, [])
        repair.instance_variable_set(:@bag, 'backpack')
        repair.instance_variable_set(:@bag_items, [])
        repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', items: []))
        allow(DRC).to receive(:message)
        allow(DRC).to receive(:bput).and_return('')
        allow(DRCC).to receive(:stow_crafting_item).and_return(true)
        allow(DRCC).to receive(:get_crafting_item) do |name, _bag, _bag_items, _belt, skip_exit|
          raise SystemExit unless skip_exit

          name == 'mortar'
        end
      end

      it 'reports a tool it cannot get and goes on with the rest' do
        allow(repair).to receive(:in_room?).and_return(true)
        expect(repair.repair_at('Catrox', 19_093, %w[bowl mortar])).to be true
        expect(DRC).to have_received(:message).with('Missing bowl, skipping')
        expect(DRC).to have_received(:bput).with('give my mortar to Catrox', any_args)
        expect(DRC).not_to have_received(:bput).with('give my bowl to Catrox', any_args)
      end
    end
  end

  # Words that are not arguments: settings files, disciplines, items the gear
  # or tool settings name. A word that is none of these stops the run before
  # anything is sent to the game, as a mistyped settings-file word always
  # stopped crossing-repair.
  describe 'a word that names nothing' do
    include_context 'a ;repair run'

    it 'stops, naming the word, before walking, banking or handing anything in' do
      expect { run_repair('lantern') }.to raise_error(SystemExit)
      expect(steps).to be_empty
      expect(messages).to eq(['Not a town or a settings file: lantern',
                              'Nor a discipline, or an item your gear or tool settings name. To repair an item by name, add it to gear (with skip_repair if plain runs should leave it).',
                              "To avoid ambiguity, please use the town's full name: https://elanthipedia.play.net/Category:Cities"])
    end

    # lich-5's DRCI.exists? would send `tap my <word>`: a mistyped
    # settings-file word ('Crossing tsak') must not reach the game, and must
    # not hand in something the character carries under that name.
    it 'sends nothing to the game (no TAP) about a word the settings do not name' do
      expect { run_repair('lantern') }.to raise_error(SystemExit)
      expect(DRCI).not_to have_received(:exists?)
    end

    # The prefix rule ('tong' names 'steel tongs') reads only a longer name
    # holding an entry: a word cut short is not the entry that holds it.
    it "stops on a short word a toolset entry starts with ('b' of 'bowl')" do
      settings.alchemy_tools = ['bowl']

      expect { run_repair('b') }.to raise_error(SystemExit)
      expect(steps).to be_empty
      expect(DRCI).not_to have_received(:exists?)
    end

    it 'stops even when the character carries something by that name' do
      carried << 'lantern'

      expect { run_repair('lantern') }.to raise_error(SystemExit)
      expect(steps).to be_empty
    end

    it 'takes an item a *_tools setting names' do
      settings.forging_tools = ['lantern']
      carried << 'lantern'

      expect { run_repair('lantern') }.not_to raise_error
      expect(steps).to include('give my lantern to Catrox')
    end

    # Ledger X2: script_summary was an argument nothing read.
    it 'no longer takes script_summary' do
      expect { run_repair('script_summary') }.to raise_error(SystemExit)
      expect(messages.first).to eq('Not a town or a settings file: script_summary')
      expect(steps).to be_empty
    end
  end

  # The town to repair in, for every mode.
  describe 'the town' do
    describe 'which town' do
      before(:each) do
        allow(DRC).to receive(:message)
        allow(DRC).to receive(:get_town_name) { |text| town_patterns.find { |_town, pattern| pattern =~ text }&.first }
        # Hara'jaal is a base-town.yaml key that lich-5's town map does not list.
        catrox = { 'id' => 19_093, 'name' => 'Catrox' }
        $test_data = OpenStruct.new(town: { 'Crossing' => { 'metal_repair' => catrox }, 'Shard' => { 'metal_repair' => catrox },
                                            'Therenborough' => { 'metal_repair' => catrox }, "Hara'jaal" => {}, 'Knife Clan' => {},
                                            'Throne City' => {} })
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: 'Crossing'))
      end

      # Bug B1: the town was rebuilt with String#capitalize, which turns
      # Mer'Kresh into Mer'kresh and leaves the short forms the town argument
      # accepts (leth, theren, ...) as names base-town.yaml has no entry for.
      {
        'leth'   => 'Leth Deriel',
        'theren' => 'Therenborough',
        'lang'   => 'Langenfirth',
        'hib'    => 'Hibarnhvidar',
        'river'  => 'Riverhaven',
        'fang'   => 'Fang Cove',
        'cross'  => 'Crossing'
      }.each do |typed, town|
        it "reads the town argument '#{typed}' as #{town}" do
          expect(repair.resolve_town(typed)).to eq(town)
        end
      end

      it "keeps the hometown Mer'Kresh as Mer'Kresh" do
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: "Mer'Kresh"))
        expect(repair.resolve_town(nil)).to eq("Mer'Kresh")
      end

      it 'accepts a town that lich-5 does not know when base-town.yaml has it under that exact name' do
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: "Hara'jaal"))
        expect(repair.resolve_town(nil)).to eq("Hara'jaal")
      end

      # The old capitalize-based reading turned 'knife clan' into Knife Clan;
      # lich-5's town map has no Knife Clan, so the base-town.yaml name is
      # matched without regard to letter case.
      it 'accepts a base-town.yaml name written in another letter case' do
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: 'knife clan'))
        expect(repair.resolve_town(nil)).to eq('Knife Clan')
      end

      it 'takes the town argument over the last drop_off town, the town settings and hometown' do
        UserVars.last_repair_town = 'Shard'
        repair.instance_variable_set(:@settings, OpenStruct.new(force_repair_town: 'Therenborough', hometown: 'Crossing'))
        expect(repair.resolve_town('leth', pick_up: true)).to eq('Leth Deriel')
      end

      it 'takes the last drop_off town over the town settings and hometown for pick_up' do
        UserVars.last_repair_town = 'Shard'
        repair.instance_variable_set(:@settings, OpenStruct.new(repair_town: 'Therenborough', hometown: 'Crossing'))
        expect(repair.resolve_town(nil, pick_up: true)).to eq('Shard')
      end

      # The drop_off town only steers pick_up now.
      it 'leaves the last drop_off town out for every other run' do
        UserVars.last_repair_town = 'Shard'
        expect(repair.resolve_town(nil)).to eq('Crossing')
      end

      it 'takes repair_town over hometown, reading its short form' do
        repair.instance_variable_set(:@settings, OpenStruct.new(repair_town: 'theren', hometown: 'Crossing'))
        expect(repair.resolve_town(nil)).to eq('Therenborough')
      end

      it 'reads force_repair_town ahead of repair_town, and repair_town ahead of fang_cove_override_town' do
        repair.instance_variable_set(:@settings, OpenStruct.new(force_repair_town: 'shard', repair_town: 'theren', hometown: 'Crossing'))
        expect(repair.resolve_town(nil)).to eq('Shard')
        repair.instance_variable_set(:@settings, OpenStruct.new(repair_town: 'theren', fang_cove_override_town: 'shard', hometown: 'Crossing'))
        expect(repair.resolve_town(nil)).to eq('Therenborough')
      end

      # The town settings all work the way crossing-repair reads them: one that
      # names no town is not used, and the run says so once it repairs.
      it 'repairs in the hometown and keeps a message for later when a town setting is not a town' do
        repair.instance_variable_set(:@settings, OpenStruct.new(repair_town: 'Crosing', hometown: 'Shard'))
        expect(repair.resolve_town(nil)).to eq('Shard')
        expect(repair.instance_variable_get(:@town_setting_problem).first).to eq('repair_town Crosing is not a town; repairing in your hometown instead, as before.')
      end

      # A town only base-town.yaml knows (Knife Clan) was never recognised by
      # crossing-repair, so the run repaired in the hometown; it still does.
      it 'repairs in the hometown, saying so, when a town only base-town.yaml knows has no repairer' do
        repair.instance_variable_set(:@settings, OpenStruct.new(repair_town: 'Knife Clan', hometown: 'Shard'))
        expect(repair.resolve_town(nil)).to eq('Shard')
        expect(repair.instance_variable_get(:@town_setting_problem).first)
          .to eq('repair_town Knife Clan names Knife Clan, which has no repairer in base-town.yaml; repairing in your hometown instead, as before.')
      end

      # A town lich-5 knows (Throne City) was used even with no repairer, and
      # the run stopped at "No repairers found"; it still is, so that stop stays.
      it 'uses a town lich-5 knows even when it has no repairer, as before' do
        repair.instance_variable_set(:@settings, OpenStruct.new(force_repair_town: 'Throne City', hometown: 'Shard'))
        expect(repair.resolve_town(nil)).to eq('Throne City')
        expect(repair.instance_variable_get(:@town_setting_problem)).to be_nil
      end

      # The last drop_off town is read first by pick_up, so a value that is not
      # a town would stop every later pick_up. It is cleared on the way out.
      it 'clears a last drop_off town that is not a town before stopping, so the next pick_up falls back' do
        UserVars.last_repair_town = 'Crosing'
        expect { repair.resolve_town(nil, pick_up: true) }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with('Could not identify town for last_repair_town: Crosing')
        expect(DRC).to have_received(:message).with('Cleared last_repair_town. The next run uses your town settings or hometown.')
        expect(UserVars.last_repair_town).to be_nil
      end

      it 'keeps the last drop_off town when the bad value came from elsewhere' do
        UserVars.last_repair_town = 'Shard'
        expect { repair.resolve_town('Crosing') }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with('Could not identify town for argument: Crosing')
        expect(UserVars.last_repair_town).to eq('Shard')
      end

      # The hometown is checked after repair_timer (#stop_on_hometown), so
      # resolve_town only reports that it found no town.
      it 'finds no town, and says nothing yet, when the hometown is not a town' do
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: 'Crosing'))
        expect(repair.resolve_town(nil)).to be_nil
        expect(DRC).not_to have_received(:message)
      end

      it 'names the hometown and stops when it is not a town' do
        repair.instance_variable_set(:@settings, OpenStruct.new(hometown: 'Crosing'))
        expect { repair.stop_on_hometown }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with('Could not identify town for hometown: Crosing')
      end

      it 'stops when no town is set anywhere' do
        repair.instance_variable_set(:@settings, OpenStruct.new)
        expect(repair.resolve_town(nil)).to be_nil
        expect { repair.stop_on_hometown }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with(/No town to repair in/)
      end
    end

    context 'from the command line' do
      include_context 'a ;repair run'

      it "goes to Leth Deriel's repairer for ';repair leth'" do
        run_repair('leth')
        expect(steps).to include('withdraw 20000 copper in Leth Deriel', 'walk to 51797', 'give my stone.mortar to Verrys')
      end

      it "goes to Mer'Kresh's repairer for a Mer'Kresh hometown" do
        settings.hometown = "Mer'Kresh"
        run_repair
        expect(steps).to include('walk to 11807', 'give my stone.mortar to Diwitt')
      end

      it 'goes to the repairer of the repair_town setting over the hometown' do
        settings.repair_town = 'Shard'
        run_repair
        expect(steps).to include('walk to 19270', 'give my stone.mortar to Ylono')
      end

      it 'says, once it repairs, that a town setting naming no town was not used' do
        settings.repair_town = 'Crosing'
        run_repair
        expect(messages).to eq(['repair_town Crosing is not a town; repairing in your hometown instead, as before.',
                                "To repair elsewhere, set it to a town's full name: https://elanthipedia.play.net/Category:Cities"])
        expect(steps).to include('walk to 19093')
      end

      it 'stops before doing anything in Fang Cove outside its opening hours' do
        game['time'] = ['It is currently night and it is late evening.']

        expect { run_repair('fang') }.to raise_error(SystemExit)
        expect(steps).to eq(['time'])
        expect(messages).to eq(['Fang Cove repair personnel are sleeping off their latest hangover, and are not available for repairs at this hour. Try back between mid-morning and sunset'])
      end

      # A timer-skipped run says only that it is not due, whatever the
      # hometown; the hometown is checked once the run would repair.
      it 'says nothing about a hometown that is not a town on a run the timer skips' do
        settings.hometown = 'Atlantis'
        UserVars.repair_timer_snap = Time.now - 60

        expect { run_repair }.to raise_error(SystemExit)
        expect(steps).to be_empty
        expect(messages).to eq(['Repair not due: last repair 1 min ago (repair_timer 180 min). Add force to repair now.'])
      end

      it 'names a hometown that is not a town, and stops before sending anything, once it would repair' do
        settings.hometown = 'Atlantis'

        expect { run_repair('force') }.to raise_error(SystemExit)
        expect(steps).to be_empty
        expect(messages).to eq(['Could not identify town for hometown: Atlantis',
                                "To avoid ambiguity, please use the town's full name: https://elanthipedia.play.net/Category:Cities"])
      end

      it 'names a town setting it cannot use as well as a bad hometown, before it stops' do
        settings.repair_town = 'Crosing'
        settings.hometown = 'Atlantis'

        expect { run_repair('force') }.to raise_error(SystemExit)
        expect(steps).to be_empty
        expect(messages).to eq(['repair_town Crosing is not a town; repairing in your hometown instead, as before.',
                                "To repair elsewhere, set it to a town's full name: https://elanthipedia.play.net/Category:Cities",
                                'Could not identify town for hometown: Atlantis',
                                "To avoid ambiguity, please use the town's full name: https://elanthipedia.play.net/Category:Cities"])
      end

      it 'does not ask the time in Fang Cove on a run the timer skips' do
        UserVars.repair_timer_snap = Time.now

        expect { run_repair('fang') }.to raise_error(SystemExit)
        expect(steps).to be_empty
      end

      it "clears the remembered drop_off town with 'reset_town', and does nothing else" do
        UserVars.last_repair_town = 'Shard'

        expect { run_repair('reset_town') }.to raise_error(SystemExit)
        expect(UserVars.last_repair_town).to be_nil
        expect(messages).to eq(['Last repair town was: Shard. Resetting.'])
        expect(steps).to be_empty
      end
    end
  end

  describe 'the Proper Forging Tool Care flag' do
    context 'while it runs' do
      include_context 'a ;repair run'

      let(:game_line) { 'Your excellent training in the ways of tool repair' }
      let(:speech) { 'Someone says, "Your excellent training in the ways of tool repair is legendary."' }
      let(:workorders_pattern) { /^(?:<[^>]+>)*Your excellent training in the ways of tool repair/i }

      it 'watches for the game line under its own flag, not for speech that quotes it' do
        run_repair
        matchers = Harness::Flags.matchers['repair-proper-repair']
        expect(matchers).not_to be_nil
        expect(matchers.any? { |pattern| pattern.match?(game_line) }).to be true
        expect(matchers.any? { |pattern| pattern.match?(speech) }).to be false
      end

      it "leaves the 'proper-repair' flag another script set up as it was" do
        Flags.add('proper-repair', workorders_pattern)
        run_repair
        expect(Harness::Flags.matchers['proper-repair']).to eq([workorders_pattern])
      end
    end

    context 'when the script ends' do
      let(:cleanups) { [] }

      before(:each) do
        # Stubbed on the top-level object the entry code runs as, so another
        # spec's top-level before_dying stub cannot swallow the block.
        allow(TOPLEVEL_BINDING.receiver).to receive(:before_dying) { |&cleanup| cleanups << cleanup }
        allow(Repair).to receive(:new)
      end

      # Bug A7: it deleted 'proper-repair', which workorders or mining-buddy
      # may be using at the same time.
      it "deletes its own flag and leaves 'proper-repair' in place" do
        Flags.add('proper-repair', /^(?:<[^>]+>)*Your excellent training in the ways of tool repair/i)
        Flags.add('repair-proper-repair', /^(?:<[^>]+>)*Your excellent training in the ways of tool repair/)
        run_lic_entry('repair.lic', 'Repair')
        cleanups.each(&:call)
        expect(Harness::Flags.matchers).to have_key('proper-repair')
        expect(Harness::Flags.matchers).not_to have_key('repair-proper-repair')
      end
    end
  end
end

# crossing-repair's hand-in engine, which every shop mode of ;repair now uses:
# the same examples crossing-repair's spec runs, against Repair.
RSpec.describe 'Repair hand-in engine' do
  let(:repair) { Repair.allocate }
  let(:equipment_manager) { double('EquipmentManager', get_item?: true, empty_hands: true) }
  let(:granzer) { { 'name' => 'Granzer', 'id' => 2_102_051 } }
  let(:mortar) { OpenStruct.new(short_name: 'mortar') }
  let(:bowl) { OpenStruct.new(short_name: 'bowl') }

  # Game responses keyed by command; anything unlisted times out ('').
  let(:responses) { {} }

  before do
    repair.instance_variable_set(:@equipment_manager, equipment_manager)
    # No belts or toolsets set, as #initialize builds them from such settings.
    repair.instance_variable_set(:@toolbelts_list, [])
    repair.instance_variable_set(:@toolset_list, [])
    allow(DRC).to receive(:bput) { |command, *_matches| responses.fetch(command, '') }
    allow(DRC).to receive(:message)
    allow(DRCT).to receive(:walk_to).and_return(true)
    # These examples are about the repairer's replies; being with the
    # repairer has its own examples ('Repair presence at the repairer').
    allow(repair).to receive(:in_room?).and_return(true)
    # Each method on its own: the run's last check before it ends has its
    # own examples ('Repair checks before it ends').
    allow(repair).to receive(:settle_before_exit).and_return(true)
    $right_hand = nil
    $left_hand = nil
  end

  after do
    $right_hand = nil
    $left_hand = nil
  end

  # Each command answers with the next game line, matched against the script's
  # own match list the way bput does: the matched text, or '' (a timeout).
  def game_says(lines_by_command)
    allow(DRC).to receive(:bput) do |command, *matches|
      line = Array(lines_by_command[command]).shift.to_s
      hit = matches.flatten.map { |m| m.is_a?(Regexp) ? m : /#{m}/i }.lazy.map { |m| line.match(m) }.find(&:itself)
      hit ? hit[0] : ''
    end
  end

  describe '#repair' do
    it 'reports failure when an undamaged item cannot be put back' do
      responses['give my mortar to Granzer'] = "I will not repair something that isn't broken"
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      expect(repair.repair('Granzer', mortar)).to be false
    end

    it 'continues past an item the character does not have' do
      allow(equipment_manager).to receive(:get_item?).and_return(false)

      expect(repair.repair('Granzer', mortar)).to be true
    end

    it 'reports failure when the repair ticket cannot be stowed' do
      responses['give my mortar to Granzer'] = 'Just give it to me again'
      responses['give Granzer'] = "Please don't lose this ticket!"
      $right_hand = 'marble mortar'
      allow(DRCI).to receive(:stow_item?).with('ticket').and_return(false)

      expect(repair.repair('Granzer', mortar)).to be false
    end

    it 'gives the item again when the repairer asks for agreement (Fang Cove wording)' do
      responses['give my mortar to Granzer'] = 'If you agree, give it to me again'
      responses['give Granzer'] = "Please don't lose this ticket!"
      $right_hand = 'marble mortar'
      allow(DRCI).to receive(:stow_item?).with('ticket').and_return(true)
      allow(repair).to receive(:fput)

      expect(repair.repair('Granzer', mortar)).to be true
      expect(DRC).to have_received(:bput).with('give Granzer', any_args)
      expect(equipment_manager).not_to have_received(:empty_hands)
    end

    it 'tries to clear its hands when the give gets no recognised response' do
      expect(equipment_manager).to receive(:empty_hands).and_return(false)

      expect(repair.repair('Granzer', mortar)).to be false
    end

    # The "You hand ... <repairer>" match was compared as a plain String, ".*"
    # and all, so it never took its branch. The line is illustrative (no logged
    # reply of this shape is on file); any reply that reaches only this pattern
    # now stows the ticket.
    it "stows the ticket when the reply is a 'You hand <repairer>' line" do
      game_says('give my mortar to Granzer' => 'You hand Granzer a marble mortar.')
      allow(DRCI).to receive(:stow_item?).with('ticket').and_return(true)

      expect(repair.repair('Granzer', mortar)).to be true
      expect(DRCI).to have_received(:stow_item?).with('ticket')
      expect(equipment_manager).not_to have_received(:empty_hands)
    end

    it "matches the 'You hand' line on the repairer's name taken literally" do
      game_says('give my mortar to Shh.yris' => "You hand Shh'yris a marble mortar.")
      allow(DRCI).to receive(:stow_item?).with('ticket')

      repair.repair('Shh.yris', mortar)
      expect(DRCI).not_to have_received(:stow_item?)
    end

    it 'gives at most four times, then puts the item back, while the repairer keeps asking for it again' do
      game_says('give my mortar to Granzer' => 'Just give it to me again', 'give Granzer' => 'Just give it to me again')
      $right_hand = 'marble mortar'
      allow(repair).to receive(:fput)

      expect(repair.repair('Granzer', mortar)).to be true
      expect(DRC).to have_received(:bput).with('give my mortar to Granzer', any_args).once
      expect(DRC).to have_received(:bput).with('give Granzer', any_args).exactly(3).times
      expect(DRC).to have_received(:message).with('*** Granzer still asked for your mortar again after 4 gives. Putting it back, unrepaired. ***')
      expect(equipment_manager).to have_received(:empty_hands)
    end
  end

  # Logged 2026-12-11: Verrys quoted 243,909 Kronars for a hauberk, the second
  # give was refused for coin, and the run waited out a 15 s timeout before
  # wearing it again unrepaired.
  describe '#repair when the repairer wants more coin than is on hand' do
    let(:hauberk) { OpenStruct.new(short_name: "ka'hurst.hauberk", name: 'hauberk') }
    let(:quote) do
      %(The Crafty Lady Verrys looks over the hauberk and says, "I could repair that in about 10 roisaen, ) +
        %(and it would cost 243909 Kronars to do so.  If you agree, give it to me again.")
    end
    let(:no_coin) { %(Crafty Lady Verrys shakes her head with a sigh.  "Sorry, sir, but you don't have the coin for that.") }
    let(:ticket) do
      %(You hand the Crafty Lady Verrys 243909 Kronars, and she gives you back a repair ticket.  ) +
        %(She says, "This should be ready in about 10 roisaen.  Please don't lose this ticket!")
    end
    let(:settings) { OpenStruct.new(hometown: 'Crossing') }

    before do
      repair.instance_variable_set(:@settings, settings)
      repair.instance_variable_set(:@hometown_data, { 'deposit' => { 'id' => 1 } })
      repair.instance_variable_set(:@repair_room, 19_073)
      allow(repair).to receive(:fput)
      allow(DRCI).to receive(:stow_item?).with('ticket').and_return(true)
      $right_hand = "ka'hurst hauberk"
    end

    it 'fetches the quoted cost, walks back and hands the item in again' do
      lines = { "give my ka'hurst.hauberk to Verrys" => [quote, quote], 'give Verrys' => [no_coin, ticket] }
      game_says(lines)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCM).to have_received(:ensure_copper_on_hand).with(243_909, settings).once
      expect(DRCT).to have_received(:walk_to).with(19_073)
      expect(equipment_manager).to have_received(:get_item?).once
      expect(DRCI).to have_received(:stow_item?).with('ticket')
      expect(equipment_manager).not_to have_received(:empty_hands)
    end

    it 'recognises the refusal, so no reply waits out the bput timeout' do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

      repair.repair('Verrys', hauberk)
      expect(DRC).to have_received(:bput).with('give Verrys', any_args) do |_command, *matches|
        expect(matches.flatten.any? { |m| no_coin.match?(m.is_a?(Regexp) ? m : /#{m}/i) }).to be true
      end
    end

    it "puts the item back on with a clear message when the bank can't cover it" do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRC).to have_received(:message).with(/Could not repair your ka'hurst.hauberk: Verrys asks 243909 copper and the bank couldn't cover it/)
      expect(equipment_manager).to have_received(:empty_hands)
      expect(DRC).to have_received(:bput).with("give my ka'hurst.hauberk to Verrys", any_args).once
    end

    # #8306: lich-5's DRCM walks to the teller before it withdraws, so a failed
    # withdrawal leaves the character at the bank, and the next item went to a
    # repairer who was not there.
    it "walks back to the repairer when the bank can't cover it, for the rest of the gear" do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCT).to have_received(:walk_to).with(19_073)
    end

    it "stops when the bank can't cover it and it cannot walk back to the repairer" do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)
      allow(DRCT).to receive(:walk_to).and_return(false)

      expect { repair.repair('Verrys', hauberk) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Could not walk back to Verrys for the rest of your gear. Stopping repair.')
    end

    it 'goes to the bank only once: a second refusal puts the item back' do
      lines = { "give my ka'hurst.hauberk to Verrys" => [quote, quote], 'give Verrys' => [no_coin, no_coin] }
      game_says(lines)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCM).to have_received(:ensure_copper_on_hand).once
      expect(DRC).to have_received(:message).with(/still says there isn't enough coin after the bank trip/)
      expect(equipment_manager).to have_received(:empty_hands)
    end

    it 'does not go to the bank when no price was quoted' do
      game_says("give my ka'hurst.hauberk to Verrys" => ['You will need more coin if I am to be repairing that!'])
      allow(DRCM).to receive(:ensure_copper_on_hand)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCM).not_to have_received(:ensure_copper_on_hand)
      expect(DRC).to have_received(:message).with(/quoted no price/)
      expect(equipment_manager).to have_received(:empty_hands)
    end

    it 'does not go to the bank in a town with no bank' do
      repair.instance_variable_set(:@hometown_data, {})
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCM).not_to have_received(:ensure_copper_on_hand)
      expect(DRC).to have_received(:message).with(/no bank listed/)
    end

    # Review of #8292 (F1): returning the put-away's result let the run carry on away from the shop.
    it 'puts the item back and stops when it cannot walk back to the repairer' do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      allow(DRCT).to receive(:walk_to).and_return(false)

      expect { repair.repair('Verrys', hauberk) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with("Could not walk back to Verrys to repair your ka'hurst.hauberk. Stopping repair.")
      expect(equipment_manager).to have_received(:empty_hands)
      expect(DRC).to have_received(:bput).with("give my ka'hurst.hauberk to Verrys", any_args).once
    end

    it 'names what is still in hand when it cannot walk back and cannot put the item away' do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      allow(DRCT).to receive(:walk_to).and_return(false)
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      allow(repair).to receive(:put_back).and_return(false)

      expect { repair.repair('Verrys', hauberk) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with("Could not walk back to Verrys to repair your ka'hurst.hauberk. Could not put away ka'hurst hauberk. Stopping repair.")
    end

    # Catrox, Crossing's metal and leather repairer, quotes in the wording most
    # repairers use, and refuses for coin in the other wording (logged
    # 2026-12-09 23:50:38, the same hauberk).
    context 'at Catrox' do
      let(:catrox_quote) do
        %(Catrox looks over the hauberk and says, "That will cost 243909 Kronars to repair.  ) +
          %(Just give it to me again if you want, and I'll have it ready in 10 roisaen.")
      end
      let(:catrox_no_coin) { %(Catrox mutters, "You will need more coin if I am to be repairing that!") }
      let(:catrox_ticket) do
        %(You hand Catrox 243909 Kronars and he gives you back a repair ticket.  Catrox says, ) +
          %("I will complete this work for you in about 10 roisaen.  Please don't lose this ticket!  You must have it to reclaim your hauberk.")
      end

      it 'reads the price from his quote, fetches it and hands the item in again' do
        lines = { "give my ka'hurst.hauberk to Catrox" => [catrox_quote, catrox_quote], 'give Catrox' => [catrox_no_coin, catrox_ticket] }
        game_says(lines)
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)

        expect(repair.repair('Catrox', hauberk)).to be true
        expect(DRCM).to have_received(:ensure_copper_on_hand).with(243_909, settings).once
        expect(DRCT).to have_received(:walk_to).with(19_073)
        expect(DRCI).to have_received(:stow_item?).with('ticket')
        expect(DRC).not_to have_received(:message).with(/quoted no price/)
      end

      # Room speech arriving ahead of Catrox's own replies: a fake quote, then
      # a fake refusal. The price must not come from speech.
      it 'does not take a price from room speech' do
        speech_quote = %(Bob says, "That will cost 9999999 Kronars to repair.  Just give it to me again if you want, and I'll have it ready in 1 roisaen.")
        speech_no_coin = %(Bob says, "You will need more coin if I am to be repairing that!")
        game_says("give my ka'hurst.hauberk to Catrox" => [speech_quote], 'give Catrox' => [speech_no_coin])
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)

        expect(repair.repair('Catrox', hauberk)).to be true
        expect(DRCM).not_to have_received(:ensure_copper_on_hand)
        expect(DRC).to have_received(:message).with(/quoted no price/)
        expect(equipment_manager).to have_received(:empty_hands)
      end

      it 'reads a price written with commas' do
        quote = catrox_quote.sub('243909', '243,909')
        game_says("give my ka'hurst.hauberk to Catrox" => [quote], 'give Catrox' => [catrox_no_coin])
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

        repair.repair('Catrox', hauberk)
        expect(DRCM).to have_received(:ensure_copper_on_hand).with(243_909, settings)
      end
    end
  end

  describe '#repair_at' do
    it 'stops handing in items after the first one that cannot be put away' do
      responses['give my mortar to Granzer'] = "I will not repair something that isn't broken"
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      $right_hand = 'marble mortar'

      expect(repair.repair_at('Granzer', 2_102_051, [mortar, bowl])).to be false
      expect(equipment_manager).not_to have_received(:get_item?).with(bowl)
    end

    it 'keeps going when the hands are empty although the put-away reported failure' do
      responses['give my mortar to Granzer'] = "I will not repair something that isn't broken"
      responses['give my bowl to Granzer'] = "I will not repair something that isn't broken"
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      expect(repair.repair_at('Granzer', 2_102_051, [mortar, bowl])).to be true
      expect(equipment_manager).to have_received(:get_item?).with(bowl)
    end

    it 'succeeds when there is nothing to repair' do
      expect(repair.repair_at('Granzer', 2_102_051, [])).to be true
    end
  end

  describe '#repair_handler' do
    let(:settings) { OpenStruct.new }
    let(:ragge) { { 'name' => 'Ragge', 'id' => 2_102_052 } }
    let(:last_repair) { Time.at(0) }

    # repair_at leaving an item in hand, the way a failed put-away does.
    def stuck_in_hand(item)
      $right_hand = item
      false
    end

    before do
      allow(repair).to receive(:repair_prep).and_return({ granzer => [mortar], ragge => [bowl] })
      allow(DRCM).to receive(:deposit_coins)
      UserVars.repair_timer_snap = last_repair
    end

    it 'stops before banking or walking when its hands cannot be emptied at the start' do
      $right_hand = 'marble mortar'

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(repair).not_to have_received(:repair_prep)
      expect(DRCT).not_to have_received(:walk_to)
      expect(DRC).to have_received(:message).with(/Could not put away marble mortar before repairing/)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'collects the tickets already out, then stops without banking, once an item is stuck in hand' do
      allow(repair).to receive(:repair_at) { stuck_in_hand('marble mortar') }
      allow(repair).to receive(:tickets_left?).and_return(false)

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(DRCM).not_to have_received(:deposit_coins)
      expect(repair).to have_received(:tickets_left?).with(ragge).ordered
      expect(repair).to have_received(:tickets_left?).with(granzer).ordered
      expect(DRC).to have_received(:message).with(/Could not put away marble mortar/)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'stops at the second repairer when only its item is stuck, after collecting the tickets' do
      allow(repair).to receive(:repair_at).with('Granzer', 2_102_051, [mortar]).and_return(true)
      allow(repair).to receive(:repair_at).with('Ragge', 2_102_052, [bowl]) { stuck_in_hand('deep bowl') }
      allow(repair).to receive(:tickets_left?).and_return(false)

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(repair).to have_received(:repair_at).with('Granzer', 2_102_051, [mortar])
      expect(repair).to have_received(:tickets_left?).with(granzer)
      expect(DRC).to have_received(:message).with(/Could not put away deep bowl/)
    end

    # Logged 2026-11-23 03:24: the pestle came back from Catrox and would not go in the
    # full pack, and the run stopped with the mortar's ticket never handed in.
    it 'hands in the other tickets with the stuck item in one hand, and names what is still in hand' do
      allow(repair).to receive(:repair_prep).and_return({ granzer => [mortar] })
      # The mortar went in for repair from the duffel bag; then the pestle stuck in hand.
      allow(repair).to receive(:repair_at) do
        repair.instance_variable_get(:@origins)['mortar'] = 'duffel bag'
        stuck_in_hand('grooved pestle')
      end
      tickets = 1
      allow(DRC).to receive(:bput) do |command, *_matches|
        case command
        when 'get my Granzer ticket'
          next 'What were you referring' if tickets.zero?

          $left_hand = 'Granzer ticket'
          'You get'
        when 'give my ticket to Granzer'
          tickets -= 1
          $left_hand = 'stone mortar'
          'takes your ticket'
        else
          ''
        end
      end
      # The full pack takes neither; the mortar goes back where it was got from.
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      allow(DRCI).to receive(:put_away_item?) do |noun, container|
        next false unless noun == 'mortar' && container == 'duffel bag'

        $left_hand = nil
        true
      end

      expect { repair.repair_handler('Crossing', settings) }.to raise_error(SystemExit)
      expect(tickets).to eq(0)
      expect($left_hand).to be_nil
      expect(DRC).to have_received(:message).with('Could not put away grooved pestle. Stopping repair.')
      expect(DRC).not_to have_received(:message).with(/Still carrying/)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'adds its flag for where items come from, and deletes it even when it stops' do
      allow(repair).to receive(:repair_at) { stuck_in_hand('marble mortar') }
      allow(repair).to receive(:tickets_left?).and_return(false)

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(Flags.matchers).not_to have_key(Repair::GOT_FROM_FLAG)
      expect(Flags.flags).not_to have_key(Repair::GOT_FROM_FLAG)
    end

    it 'does not reset the repair timer when tickets cannot be collected' do
      allow(repair).to receive(:repair_at) do
        $left_hand = 'deep bowl'
        stuck_in_hand('marble mortar') || true
      end
      responses['get my Ragge ticket'] = 'You need a free hand'

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
      expect(DRC).not_to have_received(:bput).with('get my Granzer ticket', any_args)
    end

    it 'collects every ticket from both repairers and resets the repair timer' do
      allow(repair).to receive(:repair_at).and_return(true)
      tickets = { 'Granzer' => 1, 'Ragge' => 2 }
      allow(DRC).to receive(:bput) do |command, *_matches|
        name = command[/^get my (\w+) ticket$/, 1]
        if name
          tickets[name].positive? ? 'You get' : 'What were you referring'
        elsif (name = command[/^give my ticket to (\w+)$/, 1])
          tickets[name] -= 1
          'takes your ticket'
        else
          ''
        end
      end

      expect { repair.repair_handler('Shard', settings) }.not_to raise_error
      expect(tickets).to eq({ 'Granzer' => 0, 'Ragge' => 0 })
      expect(UserVars.repair_timer_snap).not_to eq(last_repair)
    end

    # A failed walk used to skip that repairer's items without a word; the run then
    # deposited, collected and reset the repair timer as if it had repaired.
    context 'when it cannot walk to a repairer' do
      before do
        allow(DRCT).to receive(:walk_to).with(2_102_051).and_return(false)
        responses['get my Granzer ticket'] = 'What were you referring'
        responses['get my Ragge ticket'] = 'What were you referring'
      end

      it 'stops, naming the repairer and every item not handed in' do
        expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with('Could not walk to Granzer (room 2102051); not handed in: mortar, bowl. Stopping repair.')
        expect(DRC).not_to have_received(:bput).with('give my bowl to Ragge', any_args)
      end

      it 'collects the tickets already out at the repairers it can reach before it stops' do
        expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
        expect(DRC).to have_received(:bput).with('get my Ragge ticket', any_args)
        expect(DRC).not_to have_received(:bput).with('get my Granzer ticket', any_args)
      end

      # Review of #8284: a Granzer ticket left from an earlier stopped run was
      # handed to a Granzer who is not there, and that stop hid the walk message.
      it 'gives no ticket to the repairer it could not reach, and still says the walk failed' do
        responses['get my Granzer ticket'] = 'You get'

        expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
        expect(DRC).not_to have_received(:bput).with('give my ticket to Granzer', any_args)
        expect(DRC).to have_received(:message).with('Could not walk to Granzer (room 2102051); not handed in: mortar, bowl. Stopping repair.')
      end

      it 'keeps the repair timer and the coin on hand, so the next run tries again' do
        expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
        expect(UserVars.repair_timer_snap).to eq(last_repair)
        expect(DRCM).not_to have_received(:deposit_coins)
        expect(DRC).to have_received(:message).with(/run ;repair force/)
      end
    end

    it 'keeps the repair timer when a ticket is still not ready after 20 minutes' do
      allow(repair).to receive(:repair_prep).and_return({ granzer => [mortar] })
      allow(repair).to receive(:repair_at).and_return(true)
      allow(repair).to receive(:pause)
      responses['get my Granzer ticket'] = 'You get'
      responses['give my ticket to Granzer'] = "That's not ready yet"

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Your Granzer ticket was still not ready after 20 minutes. Stopping repair.')
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'names the town in the rerun command when one was given' do
      repair.instance_variable_set(:@town_arg, 'river')
      allow(repair).to receive(:repair_at) { stuck_in_hand('marble mortar') }

      expect { repair.repair_handler('Riverhaven', settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/;repair river force/)
    end

    it 'leaves the town out of the rerun command when none was given' do
      allow(repair).to receive(:repair_at) { stuck_in_hand('marble mortar') }

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/;repair force/)
    end
  end

  describe '#repair_prep' do
    let(:settings) { OpenStruct.new(hometown: 'Throne City') }

    before do
      allow(equipment_manager).to receive(:items).and_return([])
      repair.instance_variable_set(:@repair_withdrawal_amount, 10_000)
      repair.instance_variable_set(:@skip_bank, false)
      allow(DRCM).to receive(:wealth).and_return(0)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
    end

    # Throne City, Raven's Point, Ain Ghazal, Dirge, Knife Clan and Chyolvea have a
    # bank and no repairer in base-town.yaml: the run used to withdraw first.
    it 'stops before the bank in a town with a bank but no repairer' do
      repair.instance_variable_set(:@hometown_data, { 'currency' => 'Lirums', 'deposit' => { 'id' => 1 } })

      expect { repair.repair_prep('Throne City', settings) }.to raise_error(SystemExit)
      expect(DRCM).not_to have_received(:ensure_copper_on_hand)
      expect(DRC).to have_received(:message).with('No repairers found for Throne City in base-town.yaml. Please choose a different town.')
    end

    it 'names the hometown when no town was given' do
      repair.instance_variable_set(:@hometown_data, { 'currency' => 'Lirums', 'deposit' => { 'id' => 1 } })

      expect { repair.repair_prep(nil, settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/No repairers found for Throne City in/)
    end

    it 'says there is no repairer, not no bank, in a town with neither' do
      repair.instance_variable_set(:@hometown_data, { 'currency' => 'Kronars' })

      expect { repair.repair_prep('Arthe Dale', settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/No repairers found for Arthe Dale/)
      expect(DRC).not_to have_received(:message).with(/No bank specified/)
    end

    it 'withdraws the repair money in a town with a repairer' do
      repair.instance_variable_set(:@hometown_data, { 'currency' => 'Kronars', 'deposit' => { 'id' => 1 }, 'metal_repair' => granzer })

      expect(repair.repair_prep('Steelclaw Clan', settings)).to eq({ granzer => [] })
      expect(DRCM).to have_received(:ensure_copper_on_hand).with(10_000, settings)
    end
  end

  describe '#tickets_left?' do
    it 'stops the run when there is no free hand to pick up a ticket' do
      responses['get my Granzer ticket'] = 'You need a free hand'
      $right_hand = 'marble mortar'
      $left_hand = 'deep bowl'

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRCT).not_to have_received(:walk_to)
      expect(DRC).to have_received(:message).with(/holding marble mortar and deep bowl/)
    end

    it 'stops the run, saying so, when getting a ticket gets no response' do
      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRCT).not_to have_received(:walk_to)
      expect(DRC).to have_received(:message).with(/No response getting your Granzer ticket/)
    end

    it 'blames the repairer, not the hands, when the ticket is not taken' do
      responses['get my Granzer ticket'] = 'You get'
      $right_hand = 'Granzer ticket'

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/Could not hand in your Granzer ticket \(holding Granzer ticket\)/)
      expect(DRC).not_to have_received(:message).with(/Could not put away/)
      expect(equipment_manager).not_to have_received(:empty_hands)
    end

    # The ticket goes into a free hand and the item comes back in its place.
    def ticket_brings_back(item)
      allow(DRC).to receive(:bput) do |command, *_matches|
        case command
        when 'get my Granzer ticket' then 'You get'
        when 'give my ticket to Granzer'
          $right_hand ? ($left_hand = item) : ($right_hand = item)
          'takes your ticket'
        else ''
        end
      end
    end

    it 'stops the run when the returned item cannot be put away' do
      ticket_brings_back('marble mortar')
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/Could not put away marble mortar/)
    end

    it 'puts the returned item back where it was got from when the gear container will not take it' do
      ticket_brings_back('marble mortar')
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      repair.instance_variable_set(:@origins, { 'mortar' => 'duffel bag' })
      allow(DRCI).to receive(:put_away_item?).with('mortar', 'duffel bag') do
        $right_hand = nil
        true
      end

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be true
      expect(DRCI).to have_received(:put_away_item?).with('mortar', 'duffel bag')
    end

    it 'keeps going with an item already stuck in the other hand once the returned item is put away' do
      $right_hand = 'grooved pestle'
      ticket_brings_back('marble mortar')
      # empty_hands fails on the pestle but puts the mortar away.
      allow(equipment_manager).to receive(:empty_hands) do
        $left_hand = nil
        false
      end

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be true
    end

    it 'stops, naming both, when the returned item stays in hand next to a stuck one' do
      $right_hand = 'grooved pestle'
      ticket_brings_back('marble mortar')
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/Could not put away grooved pestle and marble mortar/)
    end

    it 'gets a ticket with an item stuck in one hand' do
      $right_hand = 'grooved pestle'
      responses['get my Granzer ticket'] = 'What were you referring'

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be false
    end

    it 'keeps going when the returned item is put away although the stow reported failure' do
      responses['get my Granzer ticket'] = 'You get'
      responses['give my ticket to Granzer'] = 'takes your ticket'
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be true
    end

    it 'says "an item" rather than nothing when the hands read empty' do
      responses['get my Granzer ticket'] = 'You need a free hand'

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/No free hand to get your Granzer ticket \(holding an item\)/)
    end

    it 'keeps going after a ticket is redeemed and the item put away' do
      responses['get my Granzer ticket'] = 'You get'
      responses['give my ticket to Granzer'] = 'takes your ticket'

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be true
      expect(DRCT).to have_received(:walk_to).with(2_102_051)
    end

    # lich-5 lists "I could not find what you were referring to." among GET's
    # not-found replies (common-crafting.rb CONSUMABLE_GET_COULD_NOT_FIND); not
    # seen in a log as the reply to this GET.
    it "is done, quietly, when GET says it could not find a ticket" do
      game_says('get my Granzer ticket' => 'I could not find what you were referring to.')

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be false
      expect(DRC).not_to have_received(:message)
    end

    it "does not take room speech for GET's 'could not find' reply" do
      game_says('get my Granzer ticket' => 'Bob says, "I could not find what you were referring to."')

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/No response getting your Granzer ticket/)
    end

    it 'is done, quietly, when there are no tickets left' do
      responses['get my Granzer ticket'] = 'What were you referring'

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be false
      expect(DRC).not_to have_received(:message)
    end
  end

  describe 'where an item was got from' do
    before { repair.instance_variable_set(:@origins, {}) }

    it 'reads the container from the game line (logged 2026-11-23)' do
      line = 'You get a polished belzune stone mortar from inside your duffel bag.'
      expect(line[Repair::GOT_FROM, :container]).to eq('duffel bag')
    end

    it 'reads it when the line still carries object links' do
      line = %(You get <a exist="1" noun="mortar">a polished belzune stone mortar</a> from inside your <a exist="2" noun="bag">duffel bag</a>.)
      expect(line[Repair::GOT_FROM, :container]).to eq('duffel bag')
    end

    it 'reads a container with an apostrophe' do
      line = "You get a loimic grooved pestle from inside your traveler's pack."
      expect(line[Repair::GOT_FROM, :container]).to eq("traveler's pack")
    end

    it 'reads it when the line starts with a tag' do
      line = '<pushBold/>You get a polished belzune stone mortar from inside your duffel bag.'
      expect(line[Repair::GOT_FROM, :container]).to eq('duffel bag')
    end

    # Room speech used to match anywhere in the line and could choose where an item went back.
    it 'does not take a get quoted in room speech' do
      expect('Bob says, "You get a mortar from inside your duffel bag."').not_to match(Repair::GOT_FROM)
    end

    it 'does not take a line that is not a get from a container' do
      expect('You get the feeling you are being watched.').not_to match(Repair::GOT_FROM)
      expect('Bob gets a grey stone mortar from inside his watersilk knapsack.').not_to match(Repair::GOT_FROM)
    end

    it 'notes the container the get came from' do
      Flags[Repair::GOT_FROM_FLAG] = 'You get a stick from inside your duffel bag.'.match(Repair::GOT_FROM)
      repair.note_origin('stick')
      expect(repair.instance_variable_get(:@origins)).to eq({ 'stick' => 'duffel bag' })
    end

    it 'notes nothing when the get said nothing about a container' do
      Flags[Repair::GOT_FROM_FLAG] = false
      repair.note_origin('stick')
      expect(repair.instance_variable_get(:@origins)).to eq({})
    end

    # Logged 2026-11-23: every pass after 03:24 got the mixing stick from the duffel bag,
    # heard "There isn't a scratch on that", could not put it in the full pack and stopped.
    it 'puts an undamaged item back where it was got from when the gear container will not take it' do
      stick = OpenStruct.new(short_name: 'mixing.stick', name: 'stick')
      allow(equipment_manager).to receive(:get_item?) do
        Flags[Repair::GOT_FROM_FLAG] = 'You get a grooved agonite mixing stick from inside your duffel bag.'.match(Repair::GOT_FROM)
        true
      end
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      responses['give my mixing.stick to Catrox'] = "There isn't a scratch on that"

      expect(repair.repair('Catrox', stick)).to be true
      expect(DRCI).to have_received(:put_away_item?).with('stick', 'duffel bag')
    end

    it 'does not guess a container when it does not know where the item came from' do
      stick = OpenStruct.new(short_name: 'mixing.stick', name: 'stick')
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      allow(DRCI).to receive(:put_away_item?)
      responses['give my mixing.stick to Catrox'] = "There isn't a scratch on that"

      expect(repair.repair('Catrox', stick)).to be false
      expect(DRCI).not_to have_received(:put_away_item?)
    end

    it 'forgets an earlier container when the next get said nothing' do
      Flags[Repair::GOT_FROM_FLAG] = 'You get a steel sword from inside your duffel bag.'.match(Repair::GOT_FROM)
      repair.note_origin('sword')
      Flags[Repair::GOT_FROM_FLAG] = false
      repair.note_origin('sword')
      expect(repair.instance_variable_get(:@origins)).to eq({})
    end

    # Review of #8146: two gear items share the noun; only the first get named a container.
    it 'does not put a same-noun item got from a belt into the container the first one came from' do
      steel = OpenStruct.new(short_name: 'steel.sword', name: 'sword')
      iron = OpenStruct.new(short_name: 'iron.sword', name: 'sword')
      gets = ['You get a steel sword from inside your duffel bag.'.match(Repair::GOT_FROM), false]
      allow(equipment_manager).to receive(:get_item?) do
        Flags[Repair::GOT_FROM_FLAG] = gets.shift
        true
      end
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      responses['give my steel.sword to Catrox'] = "There isn't a scratch on that"
      responses['give my iron.sword to Catrox'] = "There isn't a scratch on that"

      expect(repair.repair('Catrox', steel)).to be true
      expect(repair.repair('Catrox', iron)).to be false
      expect(DRCI).to have_received(:put_away_item?).with('sword', 'duffel bag').once
    end

    it 'leaves an item the gear container takes where the settings keep it' do
      stick = OpenStruct.new(short_name: 'mixing.stick', name: 'stick')
      repair.instance_variable_set(:@origins, { 'stick' => 'duffel bag' })
      allow(DRCI).to receive(:put_away_item?)
      responses['give my mixing.stick to Catrox'] = "There isn't a scratch on that"

      expect(repair.repair('Catrox', stick)).to be true
      expect(DRCI).not_to have_received(:put_away_item?)
    end
  end

  describe '#stop_repair' do
    let(:catrox) { { 'name' => 'Catrox', 'id' => 19_093 } }

    it 'names each ticket still carried and what it is for' do
      repair.instance_variable_set(:@repairers, [catrox])
      responses['look at my first Catrox ticket'] = 'Looking at the Catrox ticket you see it is for a polished belzune stone mortar.  You recall that your mortar should be ready by now.'
      responses['look at my second Catrox ticket'] = 'Looking at the Catrox ticket you see it is for a loimic grooved pestle.  You recall that your pestle should be ready any moment now.'
      responses['look at my third Catrox ticket'] = 'I could not find what you were referring to.'

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Still carrying Catrox ticket for polished belzune stone mortar; Catrox ticket for loimic grooved pestle.')
    end

    it 'says nothing about tickets when none is carried' do
      repair.instance_variable_set(:@repairers, [catrox])
      responses['look at my first Catrox ticket'] = 'What were you referring to?'

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).not_to have_received(:message).with(/Still carrying/)
    end

    it 'says there may be more tickets past the last ordinal it looks at' do
      repair.instance_variable_set(:@repairers, [catrox])
      Repair::TICKET_ORDINALS.each do |ordinal|
        responses["look at my #{ordinal} Catrox ticket"] = 'Looking at the Catrox ticket you see it is for a loimic slender awl.  You recall that your awl should be ready by now.'
      end

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/(Catrox ticket for loimic slender awl; ){10}possibly more Catrox tickets\./)
    end

    # The re-run used to drop the settings-file words, and so ran on another profile's settings.
    it 'keeps the town and settings-file words in the re-run command' do
      repair.instance_variable_set(:@town_arg, 'crossing')
      repair.instance_variable_set(:@settings_files, ['task'])

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Once that is sorted out, run ;repair crossing task force to finish repairing and collect any tickets.')
    end

    # Review of #8293 (F3): the re-run looks for the items named, so once the shop
    # holds every one it ends with "Nothing to repair" and never collects a ticket.
    it 'names the pick_up for the tickets after a run of named items handed one in' do
      repair.instance_variable_set(:@mode_words, ['mortar'])
      repair.instance_variable_set(:@named_items, ['mortar'])
      repair.instance_variable_set(:@handed_in, true)
      repair.instance_variable_set(:@town, 'Leth Deriel')
      repair.instance_variable_set(:@settings_files, ['task'])
      # The last check left a ticket out.
      allow(repair).to receive(:settle_before_exit).and_return(false)

      expect { repair.stop_repair('No response getting your Catrox ticket.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message)
        .with('Once that is sorted out, run ;repair mortar task force to repair what is still on you, and ;repair "Leth Deriel" pick_up task to collect the tickets.')
    end

    it 'names no pick_up when the run of named items handed nothing in' do
      repair.instance_variable_set(:@mode_words, ['mortar'])
      repair.instance_variable_set(:@named_items, ['mortar'])
      repair.instance_variable_set(:@town, 'Crossing')

      expect { repair.stop_repair('Could not walk to Catrox (room 19093); not handed in: mortar.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Once that is sorted out, run ;repair mortar force to finish repairing and collect any tickets.')
    end

    it 'looks at no tickets before the repairers are known' do
      expect { repair.stop_repair('Could not put away grooved pestle before repairing.') }.to raise_error(SystemExit)
      expect(DRC).not_to have_received(:bput)
    end

    it 'stops looking when a look gets no answer' do
      repair.instance_variable_set(:@repairers, [catrox])

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:bput).with('look at my first Catrox ticket', any_args).once
      expect(DRC).not_to have_received(:bput).with('look at my second Catrox ticket', any_args)
    end
  end

  describe '#should_repair_by_heuristic?' do
    before do
      repair.instance_variable_set(:@repair_heuristic_threshold, 2)
      repair.instance_variable_set(:@repair_heuristic_gear, %w[shield gloves])
    end

    # Outside Lich an unreadable appraisal crashed (nil[:condition]). Inside Lich the
    # nil patch (nil[...] is nil, nil + 1 is 1) made it condition 1, the worst, without
    # a word: that outcome is kept, and now named.
    it 'names an item it cannot appraise and counts it as the worst condition' do
      responses['appraise my shield quick'] = 'Appraise what'

      expect(repair.should_repair_by_heuristic?).to be true
      expect(DRC).to have_received(:message).with('Could not read the condition of your shield from APPRAISE; counting it as battered and practically destroyed.')
    end

    it 'treats an appraisal that gets no reply the same way' do
      expect(repair.should_repair_by_heuristic?).to be true
      expect(DRC).to have_received(:message).with(/Could not read the condition of your shield/)
    end

    it 'does not repair for an unreadable item with a threshold of 0, and goes on to the next item' do
      repair.instance_variable_set(:@repair_heuristic_threshold, 0)
      responses['appraise my shield quick'] = 'I could not find'
      responses['appraise my gloves quick'] = 'You think the gloves are worth about 50 kronars and is badly damaged'

      expect(repair.should_repair_by_heuristic?).to be false
      expect(DRC).to have_received(:bput).with('appraise my gloves quick', any_args)
    end

    it 'says nothing about an item it can read' do
      responses['appraise my shield quick'] = 'You think the shield is worth about 50 kronars and is in good condition'
      responses['appraise my gloves quick'] = 'You think the gloves are worth about 50 kronars and is in pristine condition'

      expect(repair.should_repair_by_heuristic?).to be false
      expect(DRC).not_to have_received(:message)
    end
  end

  describe '#turn_in_ticket' do
    before do
      allow(repair).to receive(:fput)
      allow(repair).to receive(:pause)
    end

    it 'is taken when the repairer takes the ticket' do
      responses['give my ticket to Granzer'] = 'takes your ticket'

      expect(repair.turn_in_ticket('Granzer')).to be true
    end

    it 'gives again without naming the ticket when asked to' do
      responses['give my ticket to Granzer'] = "You don't need to specify the object"
      responses['give Granzer'] = 'You hand'
      $right_hand = 'Granzer ticket'

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair).not_to have_received(:fput)
    end

    it 'swaps the ticket to the right hand before giving again' do
      responses['give my ticket to Granzer'] = "You don't need to specify the object"
      responses['give Granzer'] = 'You hand'
      $left_hand = 'Granzer ticket'

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair).to have_received(:fput).with('swap')
    end

    # Review of #8146: with an item stuck in the right hand the ticket is got into the
    # left; a bare GIVE would offer the stuck item instead of the ticket.
    it 'swaps the ticket to the right hand before giving again when the right hand holds a stuck item' do
      $right_hand = 'grooved pestle'
      $left_hand = 'Granzer ticket'
      responses['give my ticket to Granzer'] = "You don't need to specify the object"
      allow(DRC).to receive(:bput).with('give Granzer', any_args) do
        $right_hand == 'Granzer ticket' ? 'You hand' : "There isn't a scratch on that"
      end
      allow(repair).to receive(:fput).with('swap') { $right_hand, $left_hand = $left_hand, $right_hand }

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair).to have_received(:fput).with('swap').once
    end

    it 'waits and tries again while the repair is not finished' do
      replies = ['almost done', 'takes your ticket']
      allow(DRC).to receive(:bput).with('give my ticket to Granzer', any_args) { replies.shift }

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair).to have_received(:pause).with(30).once
    end

    it "waits and tries again when Verrys says the repair isn't ready" do
      # The first reply is Verrys's real game line, matched against the script's own
      # match list the way bput does; the retry is then handed in.
      not_ready = %(The Crafty Lady Verrys shakes her head.  "That's not ready yet, sir.  Check your ticket for the estimated time, and please be patient.")
      replies = [->(matches) { matches.find { |match| not_ready =~ /#{match}/i } || '' }, ->(_matches) { 'You hand' }]
      allow(DRC).to receive(:bput).with('give my ticket to Verrys', any_args) { |_command, *matches| replies.shift.call(matches) }

      expect(repair.turn_in_ticket('Verrys')).to be true
      expect(repair).to have_received(:pause).with(30).once
    end

    it 'is not taken when the give gets no response' do
      expect(repair.turn_in_ticket('Granzer')).to be false
    end

    it 'stops, naming the ticket, when it is still not ready after 20 minutes of tries 30 s apart' do
      responses['give my ticket to Granzer'] = "That's not ready yet"

      expect { repair.turn_in_ticket('Granzer') }.to raise_error(SystemExit)
      expect(repair).to have_received(:pause).with(30).exactly(40).times
      expect(DRC).to have_received(:bput).with('give my ticket to Granzer', any_args).exactly(41).times
      expect(DRC).to have_received(:message).with('Your Granzer ticket was still not ready after 20 minutes. Stopping repair.')
    end

    it 'counts the wait for each ticket afresh' do
      replies = (["That's not ready yet"] * 39) + ['takes your ticket'] + (["That's not ready yet"] * 39) + ['takes your ticket']
      allow(DRC).to receive(:bput).with('give my ticket to Granzer', any_args) { replies.shift }

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair.turn_in_ticket('Granzer')).to be true
    end

    it "gives up when the bare give is answered \"You don't need to specify the object\" too" do
      responses['give my ticket to Granzer'] = "You don't need to specify the object"
      responses['give Granzer'] = "You don't need to specify the object"
      $right_hand = 'Granzer ticket'

      expect(repair.turn_in_ticket('Granzer')).to be false
      expect(DRC).to have_received(:bput).with('give Granzer', any_args).once
    end
  end
end

# Words after the town name settings files (args.flex), as in combat-trainer:
# `repair Crossing task` reads <Character>-task.yaml as well, so a
# profile can carry its own repair_timer.
RSpec.describe 'Repair settings files named on the command line' do
  # Setup file alone, and setup merged with Testchar-task.yaml, as Lich's
  # get_settings returns them. The harness get_settings ignores its argument,
  # so the stub below answers by file list: a spec passes only if the script
  # asks for the files the command line named.
  let(:setup_timer) { 10_800 }
  let(:task_timer) { 43_200 }
  let(:profiles_dir) { File.join(script_dir, 'profiles') }
  let(:script_dir) { Dir.mktmpdir('repair-profiles') }

  around do |example|
    saved = $HOMETOWN_REGEX
    $HOMETOWN_REGEX = /^(crossing|riverhaven|shard)$/i
    example.run
  ensure
    $HOMETOWN_REGEX = saved
  end

  before do
    reset_data
    $settings_called_with = nil
    $parse_args_model = true
    stub_const('SCRIPT_DIR', script_dir)
    FileUtils.mkdir_p(profiles_dir)
    File.write(File.join(profiles_dir, 'Testchar-task.yaml'), "repair_timer: #{task_timer}\n")
    allow(DRC).to receive(:message)
    allow_any_instance_of(Repair).to receive(:repair_handler)
    allow_any_instance_of(Repair).to receive(:start_script)
    allow_any_instance_of(Repair).to receive(:get_settings) do |_repair, files|
      $settings_called_with = files
      timer = files == ['task'] ? task_timer : setup_timer
      OpenStruct.new(repair_timer: timer, sell_loot_money_on_hand: '3 silver', hometown: 'Crossing', instrument: 'zills')
    end
    allow(EquipmentManager).to receive(:new).and_return(double('EquipmentManager', items: [], wear_equipment_set?: true, empty_hands: true))
    $test_data = OpenStruct.new(town: { 'Crossing' => {} })
    UserVars.repair_timer_snap = Time.now - (4 * 3600)
  end

  after { FileUtils.rm_rf(script_dir) }

  it 'reads the settings files named after the town' do
    $script_vars = ArgParserModel.script_vars('Crossing task')

    expect { Repair.new }.to raise_error(SystemExit)

    expect($settings_called_with).to eq(['task'])
  end

  it 'still takes the town, force and debug words as arguments, not as settings files' do
    $script_vars = ArgParserModel.script_vars('Crossing force debug task')

    Repair.new

    expect($settings_called_with).to eq(['task'])
  end

  it 'names the settings files in the re-run command when it stops' do
    allow_any_instance_of(Repair).to receive(:repair_handler) { |repair, *_args| repair.stop_repair('Could not put away grooved pestle.') }
    $script_vars = ArgParserModel.script_vars('Crossing force task')

    expect { Repair.new }.to raise_error(SystemExit)
    expect(DRC).to have_received(:message).with('Once that is sorted out, run ;repair crossing task force to finish repairing and collect any tickets.')
  end

  # Ledger D1: a settings file comes first, ahead of a discipline of the same name.
  it 'reads a word as a settings file before it reads it as a discipline' do
    File.write(File.join(profiles_dir, 'Testchar-forging.yaml'), "repair_timer: 3600\n")
    $script_vars = ArgParserModel.script_vars('Crossing forging')

    repair = Repair.new

    expect($settings_called_with).to eq(['forging'])
    expect(repair.instance_variable_get(:@named_items)).to be_nil
  end

  it 'reads only the setup file when no settings file is named' do
    $script_vars = ArgParserModel.script_vars('Crossing')

    Repair.new

    expect($settings_called_with).to eq([])
  end

  # Same snap time (4 hours ago) in both: the setup file's 3-hour timer has run
  # out, the task file's 12-hour one has not.
  it "skips the repair while the named file's repair_timer has not run out" do
    $script_vars = ArgParserModel.script_vars('Crossing task')
    expect_any_instance_of(Repair).not_to receive(:repair_handler)

    expect { Repair.new }.to raise_error(SystemExit)
    expect($settings_called_with).to eq(['task'])
  end

  it "repairs on the setup file's timer when no settings file is named" do
    $script_vars = ArgParserModel.script_vars('Crossing')

    repair = Repair.new

    expect(repair).to have_received(:repair_handler)
  end

  it "repairs once the named file's shorter repair_timer has run out" do
    allow_any_instance_of(Repair).to receive(:get_settings) do |_repair, files|
      $settings_called_with = files
      OpenStruct.new(repair_timer: files == ['task'] ? 3600 : 43_200, sell_loot_money_on_hand: '3 silver', hometown: 'Crossing', instrument: 'zills')
    end
    $script_vars = ArgParserModel.script_vars('Crossing task')

    repair = Repair.new

    expect(repair).to have_received(:repair_handler)
    expect($settings_called_with).to eq(['task'])
  end

  # The comment above the unrecognized-town check: a player who named a town may
  # be far from home, and a typo must not walk them off to the default town.
  # Repair reads the settings (no settings file) before it decides, since a
  # word may also name a discipline or an item; nothing is sent to the game.
  describe 'a word that names no settings file' do
    it 'stops without repairing when the town is mistyped' do
      $script_vars = ArgParserModel.script_vars('Crosing')
      expect_any_instance_of(Repair).not_to receive(:repair_handler)

      expect { Repair.new }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Not a town or a settings file: Crosing')
      expect($settings_called_with).to eq([])
    end

    it 'stops when the settings file name is mistyped after a town' do
      $script_vars = ArgParserModel.script_vars('Crossing tsak')

      expect { Repair.new }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Not a town or a settings file: tsak')
      expect($settings_called_with).to eq([])
    end

    it 'names every unknown word but not the ones that exist' do
      $script_vars = ArgParserModel.script_vars('task foo bar')

      expect { Repair.new }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Not a town or a settings file: foo, bar')
    end

    it 'finds the file in the game-instance profile directory Lich uses' do
      instance_dir = File.join(script_dir, 'data', 'DRX')
      FileUtils.mkdir_p(instance_dir)
      File.write(File.join(instance_dir, 'Testchar-hunt.yaml'), "repair_timer: 3600\n")
      stub_const('DATA_DIR', File.join(script_dir, 'data'))
      XMLData.game = 'DRX'
      $script_vars = ArgParserModel.script_vars('Crossing hunt')

      Repair.new

      expect($settings_called_with).to eq(['hunt'])
    end
  end
end

# force_repair_town and fang_cove_override_town pick the repair town, as the
# town argument does. A value that is not a town, or names a town with no
# repairer, was always dropped without a word and the run repaired in the
# hometown. It still does (default use is unchanged), but now says so, on runs
# that repair.
RSpec.describe 'Repair town settings' do
  let(:script_dir) { Dir.mktmpdir('repair-towns') }
  let(:handled) { [] }

  # The towns DRC.get_town_name knows here; Hara'jaal is a base-town.yaml key
  # it does not know (lich-5's $HOMETOWN_REGEX_MAP has no Hara'jaal).
  let(:town_names) { { 'crossing' => 'Crossing', 'cross' => 'Crossing', 'shard' => 'Shard' } }

  around do |example|
    saved = $HOMETOWN_REGEX
    $HOMETOWN_REGEX = /^(crossing|cross|shard)$/i
    example.run
  ensure
    $HOMETOWN_REGEX = saved
  end

  before do
    reset_data
    $parse_args_model = true
    stub_const('SCRIPT_DIR', script_dir)
    FileUtils.mkdir_p(File.join(script_dir, 'profiles'))
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:get_town_name) { |text| town_names[text.to_s.downcase] }
    allow_any_instance_of(Repair).to receive(:start_script)
    allow_any_instance_of(Repair).to receive(:repair_handler) { |_repair, town, settings| handled << [town, settings.hometown] }
    allow(EquipmentManager).to receive(:new).and_return(double('EquipmentManager', wear_equipment_set?: true, empty_hands: true))
    $test_data = OpenStruct.new(town: {
      'Crossing'  => { 'metal_repair' => { 'id' => 19_093, 'name' => 'Catrox' } },
      'Shard'     => { 'metal_repair' => { 'id' => 19_270, 'name' => 'Ylono' } },
      "Hara'jaal" => { 'metal_repair' => { 'id' => 15_313, 'name' => 'Ushei' } },
      'Chyolvea'  => {}
    })
    UserVars.repair_timer_snap = Time.now - (4 * 3600)
  end

  after { FileUtils.rm_rf(script_dir) }

  def run_with(arguments, **town_settings)
    settings = OpenStruct.new(hometown: 'Shard', repair_timer: 600, sell_loot_money_on_hand: '3 silver', instrument: 'zills', **town_settings)
    allow_any_instance_of(Repair).to receive(:get_settings).and_return(settings)
    $script_vars = ArgParserModel.script_vars(arguments)
    Repair.new
  end

  it 'repairs in the hometown, as before, and says so, when force_repair_town is not a town' do
    run_with('', force_repair_town: 'Crosing')

    expect(handled).to eq([%w[Shard Shard]])
    expect(DRC).to have_received(:message).with('force_repair_town Crosing is not a town; repairing in your hometown instead, as before.')
    expect(DRC).to have_received(:message).with("To repair elsewhere, set it to a town's full name: https://elanthipedia.play.net/Category:Cities")
  end

  it 'repairs in the hometown, as before, and says so, when fang_cove_override_town is not a town' do
    run_with('', fang_cove_override_town: 'Crosing')

    expect(handled).to eq([%w[Shard Shard]])
    expect(DRC).to have_received(:message).with('fang_cove_override_town Crosing is not a town; repairing in your hometown instead, as before.')
  end

  it 'repairs in the hometown, as before, and says so, when the setting names a town with no repairer (Chyolvea)' do
    run_with('', fang_cove_override_town: 'Chyolvea')

    expect(handled).to eq([%w[Shard Shard]])
    expect(DRC).to have_received(:message).with('fang_cove_override_town Chyolvea names Chyolvea, which has no repairer in base-town.yaml; repairing in your hometown instead, as before.')
  end

  it 'says nothing about a bad town setting on a run the timer skips' do
    UserVars.repair_timer_snap = Time.now

    expect { run_with('', force_repair_town: 'Crosing') }.to raise_error(SystemExit)
    expect(handled).to be_empty
    expect(DRC).not_to have_received(:message).with(/is not a town/)
  end

  it 'repairs in the town a short force_repair_town names' do
    run_with('', force_repair_town: 'cross')
    expect(handled).to eq([%w[Crossing Crossing]])
  end

  it "takes a base-town.yaml town that DRC.get_town_name does not know yet (Hara'jaal)" do
    run_with('', force_repair_town: "Hara'jaal")
    expect(handled).to eq([["Hara'jaal", "Hara'jaal"]])
    expect(DRC).not_to have_received(:message).with(/hometown instead/)
  end

  it 'takes such a town whatever the case it is written in' do
    run_with('', force_repair_town: "hara'jaal")
    expect(handled).to eq([["Hara'jaal", "Hara'jaal"]])
  end

  it 'goes to the town argument whatever the town setting says' do
    run_with('shard', force_repair_town: 'Crosing')
    expect(handled).to eq([%w[Shard Shard]])
  end

  it 'reads force_repair_town ahead of fang_cove_override_town, as before' do
    run_with('', force_repair_town: 'Crossing', fang_cove_override_town: 'Crosing')
    expect(handled).to eq([%w[Crossing Crossing]])
  end

  # repair_town, ;repair's older name for the setting, sits between the two.
  it 'reads repair_town after force_repair_town and before fang_cove_override_town' do
    run_with('', force_repair_town: '  ', repair_town: 'Crossing', fang_cove_override_town: "Hara'jaal")
    expect(handled).to eq([%w[Crossing Crossing]])
  end

  it 'repairs in the hometown, and says so, when repair_town is not a town' do
    run_with('', repair_town: 'Crosing')
    expect(handled).to eq([%w[Shard Shard]])
    expect(DRC).to have_received(:message).with('repair_town Crosing is not a town; repairing in your hometown instead, as before.')
  end

  it 'repairs in the hometown when no town setting is given, or it is blank' do
    run_with('', force_repair_town: '  ')
    expect(handled).to eq([%w[Shard Shard]])
    expect(DRC).not_to have_received(:message).with(/Could not identify/)
  end

  # parse_args matched /force/i and /debug/i anywhere in a word, so a settings
  # file with either in its name forced the run (or turned on debug) and was
  # never read.
  describe 'mode, force and debug words as whole words only' do
    before do
      %w[workforce nodebug].each { |word| File.write(File.join(script_dir, 'profiles', "Testchar-#{word}.yaml"), "repair_timer: 99999\n") }
      allow_any_instance_of(Repair).to receive(:get_settings) do |_repair, files|
        $settings_called_with = files
        OpenStruct.new(hometown: 'Crossing', repair_timer: 99_999, sell_loot_money_on_hand: '3 silver', instrument: 'zills')
      end
      UserVars.repair_timer_snap = Time.now # the timer has not run out: only force would repair
    end

    it "reads 'workforce' as a settings file, and does not force the run" do
      $script_vars = ArgParserModel.script_vars('Crossing workforce')

      expect { Repair.new }.to raise_error(SystemExit)
      expect($settings_called_with).to eq(['workforce'])
      expect(handled).to be_empty
    end

    it "reads 'nodebug' as a settings file, and does not turn on debug" do
      $script_vars = ArgParserModel.script_vars('Crossing nodebug')

      expect { Repair.new }.to raise_error(SystemExit)
      expect($settings_called_with).to eq(['nodebug'])
      expect(DRC).not_to have_received(:message).with('Skipping repair')
    end

    it "turns on debug with 'debug', which says why a run is skipped" do
      $script_vars = ArgParserModel.script_vars('Crossing debug')

      expect { Repair.new }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Skipping repair')
    end

    it 'forces the run with force_repair, as the unanchored pattern did' do
      $script_vars = ArgParserModel.script_vars('Crossing force_repair')

      Repair.new
      expect(handled).not_to be_empty
    end

    it 'still forces the run with force' do
      $script_vars = ArgParserModel.script_vars('Crossing force')

      Repair.new
      expect(handled).to eq([%w[Crossing Crossing]])
    end

    # repair.lic matched its mode words anywhere in a word too.
    %w[drop_off pick_up self_repair reset_town].each do |mode|
      it "reads 'my_#{mode}' as a settings file, not as #{mode}" do
        File.write(File.join(script_dir, 'profiles', "Testchar-my_#{mode}.yaml"), "repair_timer: 99999\n")
        UserVars.last_repair_town = 'Shard'
        $script_vars = ArgParserModel.script_vars("Crossing my_#{mode}")

        expect { Repair.new }.to raise_error(SystemExit)
        expect($settings_called_with).to eq(["my_#{mode}"])
        expect(handled).to be_empty
        expect(UserVars.last_repair_town).to eq('Shard')
        expect(DRC).not_to have_received(:message).with(/Last repair town/)
      end
    end
  end

  describe 'debug from UserVars' do
    before { UserVars.repair_timer_snap = Time.now }

    it 'turns on debug with UserVars.repair_debug' do
      UserVars.repair_debug = true

      expect { run_with('') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Skipping repair')
    end

    it "still turns it on with crossing-repair's UserVars.crossing_repair_debug" do
      UserVars.crossing_repair_debug = true

      expect { run_with('') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Skipping repair')
    end

    it 'stays quiet with neither set' do
      expect { run_with('') }.to raise_error(SystemExit)
      expect(DRC).not_to have_received(:message).with('Skipping repair')
    end
  end
end

# The performance script the run starts for TDPs while it walks.
RSpec.describe 'Repair performance script' do
  let(:repair) { Repair.allocate }
  let(:settings) { OpenStruct.new }
  let(:exit_hooks) { [] }

  before do
    repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', empty_hands: true))
    allow(repair).to receive(:before_dying) { |&hook| exit_hooks << hook }
    allow(repair).to receive(:repair_prep).and_return({})
    allow(DRCM).to receive(:deposit_coins)
    allow(DRC).to receive(:message)
    $right_hand = nil
    $left_hand = nil
  end

  after do
    $right_hand = nil
    $left_hand = nil
  end

  # The script ends (finished, stopped or killed): Lich runs the before_dying hooks.
  def script_ends
    exit_hooks.each(&:call)
  end

  it 'starts it for the repair, and stops it when the run ends' do
    repair.repair_handler('Crossing', settings)
    expect($started_scripts).to eq([['performance', ['noclean']]])

    $running_scripts << 'performance'
    script_ends
    expect($stopped_scripts).to eq(['performance'])
  end

  it 'leaves a performance script running that it did not start' do
    allow(repair).to receive(:start_script).with('performance', ['noclean']).and_return(nil) # already running
    repair.repair_handler('Crossing', settings)

    $running_scripts << 'performance'
    script_ends
    expect($stopped_scripts).to be_empty
  end

  it 'does not start it when something it could not put away is in hand' do
    $right_hand = 'marble mortar'

    expect { repair.repair_handler('Crossing', settings) }.to raise_error(SystemExit)
    expect($started_scripts).to be_empty
  end

  it 'does not start it with an instrument to hold, or at 1750 Performance' do
    repair.repair_handler('Crossing', OpenStruct.new(instrument: 'lyre'))
    allow(DRSkill).to receive(:getrank).with('Performance').and_return(1750)
    repair.repair_handler('Crossing', settings)

    expect($started_scripts).to be_empty
  end

  # The hook used to sit after the class, stopping any performance script at exit.
  it 'adds no hook outside the class that stops a performance script' do
    main = TOPLEVEL_BINDING.receiver
    allow(main).to receive(:before_dying) { |&hook| exit_hooks << hook }
    allow(Repair).to receive(:new)

    run_lic_entry('repair.lic', 'Repair')
    $running_scripts << 'performance'
    script_ends
    expect($stopped_scripts).to be_empty
  end

  it 'is not started before the hands are checked when run from the command line' do
    $parse_args_model = true
    $script_vars = ArgParserModel.script_vars('')
    allow_any_instance_of(Repair).to receive(:get_settings).and_return(OpenStruct.new(hometown: 'Crossing', sell_loot_money_on_hand: '3 silver'))
    allow_any_instance_of(Repair).to receive(:should_repair?).and_return(true)
    allow(EquipmentManager).to receive(:new).and_return(double('EquipmentManager', wear_equipment_set?: true, empty_hands: false))
    $test_data = OpenStruct.new(town: { 'Crossing' => {} })
    $right_hand = 'marble mortar'

    expect { Repair.new }.to raise_error(SystemExit)
    expect($started_scripts).to be_empty
  end
end

RSpec.describe 'Repair presence at the repairer' do
  let(:repair) { Repair.allocate }
  # Where you stand.
  let(:location) { { room: 2071 } }
  let(:walks) { [] }

  before do
    allow(Room).to receive(:current) { location[:room] && OpenStruct.new(id: location[:room]) }
    allow(DRCT).to receive(:walk_to) do |room|
      walks << room
      location[:room] = room
      true
    end
    allow(DRC).to receive(:message)
  end

  describe '#with_repairer?' do
    it 'is true without walking when you are in the room' do
      location[:room] = 51_797

      expect(repair.with_repairer?('Verrys', 51_797)).to be true
      expect(walks).to be_empty
      expect(DRC).not_to have_received(:message)
    end

    it 'is true in the room whatever NPC names the room lists (no last-word name match)' do
      location[:room] = 51_797
      allow(DRRoom).to receive(:npcs).and_return(['smith'])

      expect(repair.with_repairer?('Unspiek', 51_797)).to be true
      expect(walks).to be_empty
    end

    it 'walks back to the room, saying so, when you are somewhere else' do
      expect(repair.with_repairer?('Verrys', 51_797)).to be true
      expect(walks).to eq([51_797])
      expect(DRC).to have_received(:message).with('*** Not with Verrys (room 51797): walking back before handing anything in. ***')
    end

    it 'walks back when the room is unknown (Room.current is nil)' do
      location[:room] = nil

      expect(repair.with_repairer?('Verrys', 51_797)).to be true
      expect(walks).to eq([51_797])
    end

    it 'is false after one walk that fails' do
      allow(DRCT).to receive(:walk_to) { |room| walks << room && false }

      expect(repair.with_repairer?('Verrys', 51_797)).to be false
      expect(walks).to eq([51_797])
    end

    it 'is false after WALK_BACKS walks that each end elsewhere (something keeps moving you)' do
      allow(DRCT).to receive(:walk_to) { |room| walks << room && true }

      expect(repair.with_repairer?('Verrys', 51_797)).to be false
      expect(walks).to eq([51_797] * Repair::WALK_BACKS)
    end
  end

  describe '#in_room?' do
    it 'is false in another room' do
      expect(repair.in_room?(51_797)).to be false
    end

    it 'is false when the room is unknown' do
      location[:room] = nil

      expect(repair.in_room?(51_797)).to be false
    end
  end

  describe '#away_from_repairer' do
    it 'names the room you are in' do
      expect(repair.away_from_repairer('Verrys', 51_797))
        .to eq('Could not stay with Verrys in room 51797 (now in room 2071); another script may be walking you elsewhere. ' \
               'Nothing more was handed in.')
    end

    it 'says nil for the room when the room is unknown' do
      location[:room] = nil

      expect(repair.away_from_repairer('Verrys', 51_797)).to include('(now in room nil)')
    end
  end

  describe '#turn_in_ticket with the repairer room' do
    it 'walks back before the give when you are away, then hands the ticket in' do
      commands = []
      allow(DRC).to receive(:bput) do |command, *_matches|
        commands << [command, location[:room]]
        'takes your ticket'
      end

      expect(repair.turn_in_ticket('Verrys', room: 51_797)).to be true
      expect(commands).to eq([['give my ticket to Verrys', 51_797]])
      expect(walks).to eq([51_797])
    end

    it 'checks again before each give: walked away while waiting for a ticket that is not ready, it walks back' do
      location[:room] = 51_797
      replies = ["That's not ready yet", 'takes your ticket']
      allow(DRC).to receive(:bput) { |_command, *_matches| replies.shift }
      allow(repair).to receive(:pause) { location[:room] = 2071 }

      expect(repair.turn_in_ticket('Verrys', room: 51_797)).to be true
      expect(walks).to eq([51_797])
    end

    it 'stops without giving when it cannot get back to the repairer' do
      allow(DRCT).to receive(:walk_to) { |room| walks << room && false }
      allow(DRC).to receive(:bput)
      allow(repair).to receive(:carried_tickets).and_return([])

      expect { repair.turn_in_ticket('Verrys', room: 51_797) }.to raise_error(SystemExit)
      expect(DRC).not_to have_received(:bput)
      expect(DRC).to have_received(:message).with(/\ACould not stay with Verrys in room 51797 .* Stopping repair\.\z/)
    end

    it 'gives without checking when no room is passed' do
      allow(DRC).to receive(:bput).and_return('takes your ticket')

      expect(repair.turn_in_ticket('Verrys')).to be true
      expect(walks).to be_empty
    end
  end

  describe '#repair away from the repairer' do
    let(:hauberk) { OpenStruct.new(short_name: "ka'hurst.hauberk", name: 'hauberk') }

    before do
      repair.instance_variable_set(:@repair_room, 51_797)
      allow(DRCT).to receive(:walk_to) { |room| walks << room && false }
      allow(DRC).to receive(:bput)
      allow(repair).to receive(:carried_tickets).and_return([])
    end

    it 'takes nothing off and gives nothing for a new item' do
      allow(repair).to receive(:get_item?)

      expect { repair.repair('Verrys', hauberk) }.to raise_error(SystemExit)
      expect(repair).not_to have_received(:get_item?)
      expect(DRC).not_to have_received(:bput)
    end

    it 'puts back the item already in hand before stopping, for a give again' do
      repair.instance_variable_set(:@gives, 1)
      allow(repair).to receive(:put_away_item).and_return(true)

      expect { repair.repair('Verrys', hauberk, true) }.to raise_error(SystemExit)
      expect(repair).to have_received(:put_away_item).with(hauberk)
      expect(DRC).not_to have_received(:bput)
    end

    it 'puts back an item brought back from the bank in hand before stopping' do
      allow(repair).to receive(:put_away_item).and_return(true)

      expect { repair.repair('Verrys', hauberk, held: true) }.to raise_error(SystemExit)
      expect(repair).to have_received(:put_away_item).with(hauberk)
    end
  end
end

RSpec.describe 'Repair checks before it ends (units)' do
  let(:repair) { Repair.allocate }
  let(:equipment_manager) { double('EquipmentManager', empty_hands: true, wear_equipment_set?: true) }
  let(:catrox) { { 'name' => 'Catrox', 'id' => 19_093 } }

  before do
    repair.instance_variable_set(:@equipment_manager, equipment_manager)
    allow(DRC).to receive(:message)
    allow(repair).to receive(:pause)
  end

  describe '#game_answering?' do
    it 'is true at the first answer to TIME, indoors or out' do
      allow(DRC).to receive(:bput).with('time', anything).and_return("It is currently summer but from here you can't tell what time it is.")

      expect(repair.game_answering?).to be true
      expect(repair).not_to have_received(:pause)
    end

    it 'waits STALL_PROBE_WAIT seconds between TIMEs that get no answer, saying so once' do
      replies = ['', '', 'It is currently spring and it is night.']
      allow(DRC).to receive(:bput) { |*_| replies.shift.to_s }

      expect(repair.game_answering?).to be true
      expect(repair).to have_received(:pause).with(Repair::STALL_PROBE_WAIT).twice
      expect(DRC).to have_received(:message).with('*** The game is not answering; waiting for it before checking the tickets. ***').once
    end

    it 'is false after STALL_PROBES TIMEs with no answer' do
      allow(DRC).to receive(:bput).and_return('')

      expect(repair.game_answering?).to be false
      expect(DRC).to have_received(:bput).exactly(Repair::STALL_PROBES).times
    end

    it 'does not take room speech for the game answering' do
      allow(DRC).to receive(:bput).and_return('')
      allow(DRC).to receive(:bput).with('time', anything) { |_command, pattern| 'Bob says, "It is currently spring."'.match(pattern) ? 'x' : '' }

      expect(repair.game_answering?).to be false
    end
  end

  describe '#settle_before_exit' do
    before { repair.instance_variable_set(:@repairers, [catrox]) }

    it 'is true, sends nothing and wears nothing, for a run that reached no repairer' do
      repair.instance_variable_set(:@repairers, nil)
      allow(DRC).to receive(:bput)

      expect(repair.settle_before_exit).to be true
      expect(DRC).not_to have_received(:bput)
      expect(equipment_manager).not_to have_received(:wear_equipment_set?)
    end

    it 'is true, collecting nothing, for a drop_off' do
      repair.instance_variable_set(:@drop_off, true)
      allow(repair).to receive(:collect_tickets)

      expect(repair.settle_before_exit).to be true
      expect(repair).not_to have_received(:collect_tickets)
    end

    it 'runs once a run: a second call gives the first answer without looking again' do
      allow(repair).to receive_messages(game_answering?: true, repairers_with_tickets: [])

      expect(repair.settle_before_exit).to be true
      expect(repair.settle_before_exit).to be true
      expect(repair).to have_received(:repairers_with_tickets).once
      expect(equipment_manager).to have_received(:wear_equipment_set?).with('standard').once
    end

    it 'is true when the last round collected the tickets (it looks once more)' do
      carrying = [[catrox], [catrox], [catrox], []]
      allow(repair).to receive(:game_answering?).and_return(true)
      allow(repair).to receive(:repairers_with_tickets) { carrying.shift }
      allow(repair).to receive(:collect_tickets)

      expect(repair.settle_before_exit).to be true
      expect(repair).to have_received(:collect_tickets).exactly(Repair::COLLECT_ROUNDS).times
    end

    it 'turns a stop while collecting into another round, not an exit' do
      allow(repair).to receive(:game_answering?).and_return(true)
      carrying = [[catrox], []]
      allow(repair).to receive(:repairers_with_tickets) { carrying.shift }
      allow(repair).to receive(:collect_tickets) { repair.stop_repair('No response getting your Catrox ticket.') }

      expect(repair.settle_before_exit).to be true
      expect(DRC).to have_received(:message).with('*** No response getting your Catrox ticket. Looking again. ***')
    end

    it 'wears the set even when the game does not answer' do
      allow(repair).to receive(:game_answering?).and_return(false)

      expect(repair.settle_before_exit).to be false
      expect(equipment_manager).to have_received(:wear_equipment_set?).with('standard')
    end

    it 'leaves no stop raising Unsettled once it has finished' do
      allow(repair).to receive_messages(game_answering?: true, repairers_with_tickets: [], carried_tickets: [])
      repair.settle_before_exit

      expect { repair.stop_repair('Something.') }.to raise_error(SystemExit)
    end
  end
end

# Default use, driven from the command line: training-manager after every
# hunt, by hand with no words or a town, and t2 task profiles. Plain ;repair
# makes the same run crossing-repair makes, step for step.
RSpec.describe ';repair in default use' do
  it_behaves_like 'the repair default use', Repair, 'repair'
end

# Lich keeps Repair between runs and evaluates the class body again on each
# start (reload_lic_class). An older repair.lic defined every method on the
# class itself; such a method must not win over the unit that holds it now.
RSpec.describe 'Repair started in Lich after an older repair.lic ran' do
  def define_on_class(name, body)
    Repair.class_eval { define_method(name, &body) }
  end

  def owner_of(name)
    Repair.instance_method(name).owner
  end

  around do |example|
    verbose = $VERBOSE
    $VERBOSE = nil # the second run re-assigns every constant, which only warns
    example.run
  ensure
    $VERBOSE = verbose
    %i[should_repair? unknown_repairer_names].each do |name|
      Repair.send(:remove_method, name) if owner_of(name) == Repair
    end
  end

  it 'runs the unit body of a method the older run defined on the class' do
    define_on_class(:should_repair?, -> { :older_body })

    reload_lic_class('repair.lic', 'Repair')

    expect(owner_of(:should_repair?)).to eq(Repair::Schedule)
  end

  it 'runs the unit body of a private method the older run defined on the class' do
    define_on_class(:unknown_repairer_names, ->(_names) { :older_body })
    Repair.send(:private, :unknown_repairer_names)

    reload_lic_class('repair.lic', 'Repair')

    expect(owner_of(:unknown_repairer_names)).to eq(Repair::Repairers)
    expect(Repair.private_method_defined?(:unknown_repairer_names)).to be(true)
  end
end

# Fang Cove's opening hours come from TIME. Its reply has three forms; the
# pattern knew only the outdoor one, so indoors (and under cloud) bput waited
# out its timeout before counting the cove open. Every reply here is verbatim
# from the logs (December 2026).
RSpec.describe 'Repair#fang_closed? (units)' do
  let(:repair) { Repair.allocate }
  let(:timed_out) { [] }

  # The game answers TIME with +reply+. Like lich-5's DRC.bput, the stub
  # returns only the text the pattern matched, or '' after a timeout when it
  # doesn't match.
  def time_reply(reply)
    allow(DRC).to receive(:bput).with('time', anything) do |_command, pattern|
      hit = reply.match(pattern)
      next hit[0] if hit

      timed_out << reply
      ''
    end
  end

  {
    'It is currently fall and it is night.'               => true,
    'It is currently fall and it is approaching sunrise.' => true,
    'It is currently fall and it is dawn.'                => true,
    'It is currently summer and it is early morning.'     => true,
    'It is currently fall and it is late evening.'        => true,
    'It is currently fall and it is mid-morning.'         => false,
    'It is currently summer and it is dusk.'              => false,
    'It is currently fall and it is sunset.'              => false
  }.each do |reply, closed|
    it "is #{closed ? 'closed' : 'open'} at #{reply.inspect}" do
      time_reply(reply)
      expect(repair.fang_closed?).to be closed
      expect(timed_out).to be_empty
    end
  end

  it 'takes the indoor reply at once (no timeout) and counts it open, naming no time' do
    time_reply("It is currently fall but from here you can't tell what time it is.")
    expect(repair.fang_closed?).to be false
    expect(timed_out).to be_empty
  end

  it 'takes the under-cloud reply at once and counts it open (daytime)' do
    time_reply('It is currently summer and you believe it is daytime.')
    expect(repair.fang_closed?).to be false
    expect(timed_out).to be_empty
  end

  it 'counts no reply at all as open' do
    allow(DRC).to receive(:bput).with('time', anything).and_return('')
    expect(repair.fang_closed?).to be false
  end
end
