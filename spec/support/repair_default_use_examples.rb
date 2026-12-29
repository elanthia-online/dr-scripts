require 'fileutils'
require 'ostruct'
require 'tmpdir'
require 'yaml'

# The repair script's default use, as players and scripts run it today:
#   - training-manager after every hunt: no words, or `force` every
#     repair_every hunts (it waits for the script to finish);
#   - by hand with no words, or with a town (`shard`);
#   - t2 task profiles: `Crossing task` (a town, then a settings-file word).
#
# Each example starts the script the way Lich does (the class's .new with the
# words in $script_vars, parsed like lich-5's ArgParser) and stubs only what
# the script reaches out to: the game (DRC.bput, fput, pause), walking, the
# bank, the gear (EquipmentManager), the settings and data/base-town.yaml. It
# then reads back every step in order, the messages, and
# UserVars.repair_timer_snap. Nothing inside the script is stubbed, so the
# examples hold any script that takes over this job to the same steps.
#
#   it_behaves_like 'the repair default use', CrossingRepair, 'crossing-repair'
#
# Game lines: the Catrox quote, ticket and "more coin" lines are logged ones
# (2026-12-09); the mortar's quote is that quote with the item and price
# changed. Where no full line is on file, the reply is the text the script
# waits for ('takes your ticket', "That's not ready yet").
#
# training-manager (repair_every) reads UserVars.repair_timer_snap before and
# after the run and counts a forced run as finished only when it changed, so
# the snap must change only at the end of a finished run.
RSpec.shared_examples 'the repair default use' do |script_class, script_name|
  let(:repair_script) { script_class }
  let(:town_data) { YAML.load_file(File.expand_path('../../data/base-town.yaml', __dir__), aliases: true) }

  # An excerpt of lich-5's $HOMETOWN_REGEX_MAP (drvariables.rb), which
  # DRC.get_town_name reads: the first town whose pattern matches.
  let(:town_patterns) do
    {
      'Crossing'    => /^(cross(ing)?)$/i,
      'Leth Deriel' => /^(leth( deriel)?)$/i,
      'Shard'       => /^(shard)$/i,
      'Fang Cove'   => /^(fang( cove)?)$/i
    }
  end

  # Gear as EquipmentManager#items gives it. The shield is marked skip_repair.
  let(:mortar) { OpenStruct.new(name: 'mortar', short_name: 'stone.mortar', short_regex: /\bstone.*\bmortar/i, leather: false, skip_repair: false) }
  let(:hauberk) { OpenStruct.new(name: 'hauberk', short_name: 'mail.hauberk', short_regex: /\bmail.*\bhauberk/i, leather: false, skip_repair: false) }
  let(:shield) { OpenStruct.new(name: 'shield', short_name: 'target.shield', short_regex: /\btarget.*\bshield/i, leather: false, skip_repair: true) }
  let(:gear) { [mortar, hauberk, shield] }

  # <Character>-setup.yaml: a three-hour repair_timer, 20,000 copper to take
  # to the repairer, 3 copper to keep after the deposit.
  let(:setup) do
    { hometown: 'Crossing', repair_timer: 10_800, repair_withdrawal_amount: 20_000,
      sell_loot_money_on_hand: '3 copper', sort_auto_head: true }
  end
  # <Character>-<word>.yaml for each settings-file word, merged over setup.
  let(:profiles) { {} }
  let(:last_repair) { Time.now - (4 * 3600) }

  let(:script_dir) { Dir.mktmpdir('repair-default-use') }
  let(:steps) { [] }
  let(:snaps) { [] }
  let(:messages) { [] }
  let(:settings_files_read) { [] }
  # Game replies per command, in order; a command with none left gets no
  # reply (DRC.bput's '' after its timeout).
  let(:game) { {} }
  # The room the last walk ended in (nil before any walk), and the repairers
  # base-town.yaml puts there: what repair.lic checks before each give.
  let(:location) { { room: nil } }
  # Tickets the repairers have given and not yet taken back: what
  # DRCI.exists? finds for "<repairer> ticket" (crossing-repair never asks).
  let(:tickets_out) { [0] }
  # What each ticket handed in brings back, in order; then the stone mortar.
  let(:returned_items) { [] }

  let(:catrox_quote) do
    %(Catrox looks over the hauberk and says, "That will cost 243909 Kronars to repair.  ) +
      %(Just give it to me again if you want, and I'll have it ready in 10 roisaen.")
  end
  let(:mortar_quote) { catrox_quote.sub('the hauberk', 'the mortar').sub('243909', '1250') }
  let(:catrox_ticket) do
    %(You hand Catrox 243909 Kronars and he gives you back a repair ticket.  Catrox says, ) +
      %("I will complete this work for you in about 10 roisaen.  Please don't lose this ticket!  You must have it to reclaim your hauberk.")
  end
  let(:catrox_no_coin) { %(Catrox mutters, "You will need more coin if I am to be repairing that!") }
  let(:no_ticket) { 'What were you referring to?' }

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
    $test_data = OpenStruct.new(town: town_data, crafting: { 'blacksmithing' => {} })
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
    allow(Room).to receive(:current) { OpenStruct.new(id: location[:room]) }
    allow(DRCI).to receive(:exists?) { |name| name.end_with?(' ticket') && tickets_out[0].positive? }
    allow(DRCM).to receive(:ensure_copper_on_hand) do |copper, settings, town = nil|
      step("withdraw #{copper} copper in #{town || settings.hometown}")
      true
    end
    allow(DRCM).to receive(:deposit_coins) do |keep, settings, town = nil|
      step("deposit all but #{keep} copper in #{town || settings.hometown}")
    end
    allow(DRCI).to receive(:stow_item?) do |item|
      step("stow #{item}")
      $right_hand = nil
      true
    end
    allow(EquipmentManager).to receive(:new).and_return(equipment)

    allow_any_instance_of(script_class).to receive(:get_settings) do |_script, files = nil|
      files = Array(files)
      settings_files_read << files
      OpenStruct.new(files.reduce(setup) { |merged, word| merged.merge(profiles.fetch(word, {})) })
    end
    allow_any_instance_of(script_class).to receive(:fput) { |_script, command| step(command) }
    allow_any_instance_of(script_class).to receive(:pause) { |_script, seconds| step("pause #{seconds}") }
  end

  after do
    FileUtils.rm_rf(script_dir)
    $right_hand = nil
    $left_hand = nil
  end

  # EquipmentManager: wears the standard set, gets an item into the right
  # hand, puts whatever is in hand away.
  let(:equipment) do
    double('EquipmentManager', items: gear).tap do |manager|
      allow(manager).to receive(:wear_equipment_set?) do |set|
        step("wear #{set} set")
        true
      end
      allow(manager).to receive(:get_item?) do |item|
        step("get #{item.short_name}")
        $right_hand = item.short_name.tr('.', ' ')
        true
      end
      allow(manager).to receive(:empty_hands) do
        step('empty hands')
        $right_hand = nil
        $left_hand = nil
        true
      end
    end
  end

  # Records a step, and the snap as it stood when the step was taken.
  def step(text)
    steps << text
    snaps << UserVars.repair_timer_snap
  end

  # The next game line for the command, matched against what the script
  # waits for the way DRC.bput does: the first pattern that matches gives
  # back the text it matched, nothing that matches gives ''. A ticket got
  # goes into the right hand, and a ticket handed in brings the item back.
  def answer(command, patterns)
    line = Array(game[command]).shift.to_s
    line = 'It is currently spring and it is night.' if line.empty? && command == 'time'
    tickets_out[0] += 1 if command.start_with?('give ') && line.include?("Please don't lose this ticket")
    tickets_out[0] -= 1 if command.start_with?('give my ticket') && line.include?('takes your ticket')
    $right_hand = 'Catrox ticket' if command.start_with?('get my') && line.start_with?('You get')
    $right_hand = returned_items.shift || 'stone mortar' if command.start_with?('give my ticket') && line.include?('takes your ticket')
    hit = patterns.flatten.lazy.map { |pattern| line.match(pattern.is_a?(Regexp) ? pattern : /#{pattern}/i) }.find(&:itself)
    hit ? hit[0] : ''
  end

  # The run's last check repair.lic adds before the sort: it wears the
  # standard set again (crossing-repair has none).
  let(:last_check) { script_name == 'repair' ? ['wear standard set'] : [] }
  # repair.lic's last check before a stop (crossing-repair has none): it sends
  # TIME, collects any ticket it finds, and wears the standard set. Its own
  # notes start with "*** ".
  let(:repair_checks) { script_name == 'repair' }
  let(:stop_check) { repair_checks ? ['time', 'wear standard set'] : [] }

  # The steps before the last check, and the messages without its notes.
  def before_check = steps.take_while { |step| !(repair_checks && step == 'time') && !step.start_with?('look at my') }
  def stop_messages = messages.reject { |message| message.start_with?('*** ') }

  # Starts the script with the words given, as `;<script> <words>` or
  # training-manager's call does.
  def run_script(words = '')
    $script_vars = ArgParserModel.script_vars(words)
    repair_script.new
  end

  # Writes <Character>-<word>.yaml where the script looks for settings files.
  def settings_file(word, **settings)
    File.write(File.join(script_dir, 'profiles', "Testchar-#{word}.yaml"), settings.to_yaml)
    profiles[word] = settings
  end

  # Catrox takes both items (quote, then ticket) and has both ready.
  def catrox_repairs_both
    game['give my stone.mortar to Catrox'] = [mortar_quote]
    game['give my mail.hauberk to Catrox'] = [catrox_quote]
    game['give Catrox'] = [catrox_ticket, catrox_ticket]
    game['get my Catrox ticket'] = ['You get a Catrox ticket from inside your pack.', 'You get a Catrox ticket from inside your pack.', no_ticket]
    game['give my ticket to Catrox'] = ['takes your ticket', 'takes your ticket']
  end

  # The steps of a full run at Catrox in Crossing, both items repaired.
  let(:full_run_at_catrox) do
    [
      'wear standard set', 'empty hands',
      'withdraw 20000 copper in Crossing',
      'walk to 19093',
      'get stone.mortar', 'give my stone.mortar to Catrox', 'give Catrox', 'stow ticket',
      'get mail.hauberk', 'give my mail.hauberk to Catrox', 'give Catrox', 'stow ticket',
      'deposit all but 3 copper in Crossing',
      'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'empty hands',
      'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'empty hands',
      'get my Catrox ticket',
      *last_check,
      'sort auto head'
    ]
  end

  describe 'a full run (no words: training-manager after a hunt once repair_timer has run out)' do
    before { catrox_repairs_both }

    it 'banks, hands every item not marked skip_repair to the repairer, deposits, collects every ticket, then sorts' do
      expect { run_script }.not_to raise_error

      expect(steps).to eq(full_run_at_catrox)
      expect(settings_files_read).to eq([[]])
    end

    it 'says nothing while it does so' do
      run_script
      expect(messages).to be_empty
    end

    it 'starts the performance script for the walk' do
      run_script
      expect($started_scripts).to eq([['performance', ['noclean']]])
    end

    it 'leaves out the sort when sort_auto_head is not set' do
      setup[:sort_auto_head] = nil
      run_script
      expect(steps).to eq(full_run_at_catrox - ['sort auto head'])
    end

    it 'writes UserVars.repair_timer_snap only at the end, after the last ticket' do
      run_script

      expect(snaps[0...-1]).to all(eq(last_repair))
      expect(steps.last).to eq('sort auto head')
      expect(snaps.last).to be_within(5).of(Time.now)
      expect(UserVars.repair_timer_snap).to be_within(5).of(Time.now)
    end
  end

  describe 'the repair timer' do
    # Nothing is sent to the game either way. crossing-repair says nothing;
    # ;repair prints one line (user decision, review of #8292).
    it 'sends nothing to the game while repair_timer has not run out, and says at most that it is not due' do
      UserVars.repair_timer_snap = Time.now - 600

      expect { run_script }.to raise_error(SystemExit)
      expect(steps).to be_empty
      if script_name == 'repair'
        expect(messages.size).to eq(1)
        expect(messages.first).to start_with('Repair not due: ')
      else
        expect(messages).to be_empty
      end
      expect($started_scripts).to be_empty
    end

    it 'leaves UserVars.repair_timer_snap alone on a run the timer skips' do
      UserVars.repair_timer_snap = snap = Time.now - 600

      expect { run_script }.to raise_error(SystemExit)
      expect(UserVars.repair_timer_snap).to eq(snap)
    end

    it 'starts the timer on the first run ever (no snap yet), and waits a full repair_timer' do
      UserVars.repair_timer_snap = nil

      expect { run_script }.to raise_error(SystemExit)
      expect(steps).to be_empty
      expect(UserVars.repair_timer_snap).to be_within(5).of(Time.now)
    end

    it 'repairs only when forced while repair_timer is not set and no heuristic is set' do
      setup[:repair_timer] = nil
      UserVars.repair_timer_snap = Time.now - (365 * 86_400)

      expect { run_script }.to raise_error(SystemExit)
      expect(steps).to be_empty
    end
  end

  describe "'force' (training-manager every repair_every hunts)" do
    before do
      catrox_repairs_both
      UserVars.repair_timer_snap = Time.now - 600
    end

    it 'runs the full repair although repair_timer has not run out' do
      expect { run_script('force') }.not_to raise_error
      expect(steps).to eq(full_run_at_catrox)
    end

    it 'runs it with no repair_timer set' do
      setup[:repair_timer] = nil
      run_script('force')
      expect(steps).to eq(full_run_at_catrox)
    end

    it 'takes force_repair as the same word' do
      run_script('force_repair')
      expect(steps).to eq(full_run_at_catrox)
    end
  end

  describe 'repair_heuristic_gear and repair_heuristic_threshold' do
    before do
      catrox_repairs_both
      UserVars.repair_timer_snap = Time.now - 600
      setup.merge!(repair_heuristic_gear: ['shield'], repair_heuristic_threshold: 2)
    end

    # The appraisal line's shape comes from the script's condition pattern
    # ("You ... and is <condition>"); no full line is on file.
    it 'runs the full repair, before repair_timer runs out, when a listed item appraises at the threshold or worse' do
      game['appraise my shield quick'] = ['You think the shield is worth about 50 kronars and is badly damaged.']

      expect { run_script }.not_to raise_error
      expect(steps).to eq(['appraise my shield quick'] + full_run_at_catrox)
    end

    it 'appraises and goes no further when every listed item is in better condition' do
      game['appraise my shield quick'] = ['You think the shield is worth about 50 kronars and is in good condition.']

      expect { run_script }.to raise_error(SystemExit)
      expect(steps).to eq(['appraise my shield quick'])
    end
  end

  describe 'a town (by hand: `;<script> shard`)' do
    before do
      game['give my stone.mortar to Ylono'] = [mortar_quote.sub('Catrox', 'Ylono')]
      game['give Ylono'] = ["Please don't lose this ticket!"]
      game['get my Ylono ticket'] = ['You get a Ylono ticket from inside your pack.', no_ticket]
      game['give my ticket to Ylono'] = ['takes your ticket']
    end

    let(:gear) { [mortar] }

    it "banks in that town and repairs at its repairer (Ylono, Shard), whatever the hometown" do
      expect { run_script('shard') }.not_to raise_error

      expect(steps).to eq([
                            'wear standard set', 'empty hands',
                            'withdraw 20000 copper in Shard',
                            'walk to 19270',
                            'get stone.mortar', 'give my stone.mortar to Ylono', 'give Ylono', 'stow ticket',
                            'deposit all but 3 copper in Shard',
                            'get my Ylono ticket', 'walk to 19270', 'give my ticket to Ylono', 'empty hands',
                            'get my Ylono ticket',
                            *last_check,
                            'sort auto head'
                          ])
    end

    it 'names the town in the re-run command when it stops' do
      allow(DRCT).to receive(:walk_to).and_return(false)
      game['get my Ylono ticket'] = [no_ticket]

      expect { run_script('shard') }.to raise_error(SystemExit)
      expect(messages.last).to eq("Once that is sorted out, run ;#{script_name} shard force to finish repairing and collect any tickets.")
    end
  end

  describe 'a settings-file word (t2 task profiles: `Crossing task`)' do
    before { catrox_repairs_both }

    it 'reads <Character>-task.yaml over the setup file and repairs in the town named' do
      settings_file('task', repair_timer: 3600)

      expect { run_script('Crossing task') }.not_to raise_error
      expect(settings_files_read).to eq([['task']])
      expect(steps).to eq(full_run_at_catrox)
    end

    it "goes by the task file's repair_timer, not the setup file's" do
      settings_file('task', repair_timer: 43_200)

      expect { run_script('Crossing task') }.to raise_error(SystemExit)
      expect(steps).to be_empty
    end

    it 'keeps the town and the word in the re-run command when it stops' do
      settings_file('task', repair_timer: 3600)
      allow(DRCT).to receive(:walk_to).and_return(false)
      game['get my Catrox ticket'] = [no_ticket]

      expect { run_script('Crossing task') }.to raise_error(SystemExit)
      expect(messages.last).to eq("Once that is sorted out, run ;#{script_name} crossing task force to finish repairing and collect any tickets.")
    end

    it 'stops before doing anything when a word names no settings file' do
      expect { run_script('Crossing tsak') }.to raise_error(SystemExit)
      expect(messages.first).to eq('Not a town or a settings file: tsak')
      expect(steps).to be_empty
    end
  end

  describe 'fang_cove_override_town' do
    before do
      catrox_repairs_both
      setup.merge!(hometown: 'Fang Cove', fang_cove_override_town: 'Crossing')
    end

    it 'banks and repairs in the override town instead of Fang Cove' do
      expect { run_script }.not_to raise_error
      expect(steps).to eq(full_run_at_catrox)
      expect(messages).to be_empty
    end
  end

  describe 'a repairer who wants more coin than is on hand' do
    let(:gear) { [hauberk] }

    before do
      game['give my mail.hauberk to Catrox'] = [catrox_quote, catrox_quote]
      game['give Catrox'] = [catrox_no_coin, catrox_ticket]
      game['get my Catrox ticket'] = ['You get a Catrox ticket from inside your pack.', no_ticket]
      game['give my ticket to Catrox'] = ['takes your ticket']
    end

    it 'fetches the quoted price from the bank, walks back and hands the item in again, once' do
      expect { run_script }.not_to raise_error

      expect(steps).to eq([
                            'wear standard set', 'empty hands',
                            'withdraw 20000 copper in Crossing',
                            'walk to 19093',
                            'get mail.hauberk', 'give my mail.hauberk to Catrox', 'give Catrox',
                            'withdraw 243909 copper in Crossing', 'walk to 19093',
                            'give my mail.hauberk to Catrox', 'give Catrox', 'stow ticket',
                            'deposit all but 3 copper in Crossing',
                            'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'empty hands',
                            'get my Catrox ticket',
                            *last_check,
                            'sort auto head'
                          ])
      expect(messages).to eq(['Fetched 243909 copper to repair your mail.hauberk; going back to Catrox.'])
    end

    # #8306: the hauberk is handed in (its ticket is out), the mortar needs more
    # coin, and the bracer is still to come. The bank trip leaves the character
    # away from Catrox, so nothing more may be given until the walk back works.
    context 'with a ticket already out and an item still to hand in' do
      let(:bracer) { OpenStruct.new(name: 'bracer', short_name: 'iron.bracer', leather: false, skip_repair: false) }
      let(:gear) { [hauberk, mortar, bracer] }
      let(:hauberk_ticket) { 'Looking at the Catrox ticket you see it is for a mail hauberk.  You recall that your hauberk should be ready any moment now.' }
      let(:walks) { [] }

      before do
        game['give my mail.hauberk to Catrox'] = [catrox_quote]
        game['give my stone.mortar to Catrox'] = [mortar_quote]
        game['give my iron.bracer to Catrox'] = ["I will not repair something that isn't broken"]
        game['give Catrox'] = [catrox_ticket, catrox_no_coin]
        # repair.lic's last check collects the hauberk's ticket before the stop
        # looks, so no ticket is left for the LOOK to find.
        game['look at my first Catrox ticket'] = [repair_checks ? 'I could not find what you were referring to.' : hauberk_ticket]
        game['look at my second Catrox ticket'] = ['I could not find what you were referring to.']
      end

      # What the stop says is still carried: nothing once repair.lic's last
      # check has collected the hauberk's ticket.
      let(:still_carrying) { repair_checks ? [] : ['Still carrying Catrox ticket for mail hauberk.'] }

      # Walks succeed or fail in turn: the first is to Catrox, the second the walk back.
      def walks_succeed(*results)
        allow(DRCT).to receive(:walk_to) do |room|
          step("walk to #{room}")
          walked = results.empty? || results.shift
          location[:room] = room if walked
          walked
        end
      end

      def bank_covers(covered)
        allow(DRCM).to receive(:ensure_copper_on_hand) do |copper, settings, town = nil|
          step("withdraw #{copper} copper in #{town || settings.hometown}")
          copper == 20_000 || covered
        end
      end

      it 'stops when the walk back from the bank fails: no further give, no deposit, the ticket named, the timer kept' do
        walks_succeed(true, false)
        bank_covers(true)

        expect { run_script }.to raise_error(SystemExit)
        expect(before_check.last(3)).to eq(['withdraw 1250 copper in Crossing', 'walk to 19093', 'empty hands'])
        # With no ticket left, the stop's first LOOK finds none and it looks no further.
        looks = ['look at my first Catrox ticket', 'look at my second Catrox ticket'].first(repair_checks ? 1 : 2)
        expect(steps.last(looks.size)).to eq(looks)
        expect(before_check).not_to include('give my iron.bracer to Catrox', 'get my Catrox ticket')
        # repair.lic's last check hands in the hauberk's ticket and finds no more.
        expect(steps.count('give my ticket to Catrox')).to eq(repair_checks ? 1 : 0)
        expect(steps).not_to include('give my iron.bracer to Catrox')
        expect(steps.count('give my stone.mortar to Catrox')).to eq(1)
        expect(steps.grep(/\Adeposit/)).to be_empty
        expect(stop_messages).to eq(['Fetched 1250 copper to repair your stone.mortar; going back to Catrox.',
                                     'Could not walk back to Catrox to repair your stone.mortar. Stopping repair.',
                                     *still_carrying,
                                     "Once that is sorted out, run ;#{script_name} force to finish repairing and collect any tickets."])
        expect(UserVars.repair_timer_snap).to eq(last_repair)
      end

      it "walks back to the repairer when the bank can't cover the price, then hands in the rest" do
        bank_covers(false)
        game['get my Catrox ticket'] = ['You get a Catrox ticket from inside your pack.', no_ticket]
        game['give my ticket to Catrox'] = ['takes your ticket']

        expect { run_script }.not_to raise_error
        expect(steps).to include('withdraw 1250 copper in Crossing')
        expect(steps.drop_while { |line| line != 'withdraw 1250 copper in Crossing' }.take(5))
          .to eq(['withdraw 1250 copper in Crossing', 'empty hands', 'walk to 19093', 'get iron.bracer', 'give my iron.bracer to Catrox'])
        expect(messages).to eq(["*** Could not repair your stone.mortar: Catrox asks 1250 copper and the bank couldn't cover it. Putting it back, unrepaired. ***"])
        expect(UserVars.repair_timer_snap).to be_within(5).of(Time.now)
      end

      it "stops when the bank can't cover the price and the walk back fails" do
        walks_succeed(true, false)
        bank_covers(false)

        expect { run_script }.to raise_error(SystemExit)
        expect(before_check).not_to include('give my iron.bracer to Catrox', 'get my Catrox ticket')
        expect(steps).not_to include('give my iron.bracer to Catrox')
        expect(steps.count('give my ticket to Catrox')).to eq(repair_checks ? 1 : 0)
        expect(steps.grep(/\Adeposit/)).to be_empty
        expect(messages).to eq(["*** Could not repair your stone.mortar: Catrox asks 1250 copper and the bank couldn't cover it. Putting it back, unrepaired. ***",
                                *(repair_checks ? ['*** Still carrying Catrox tickets: collecting them before the run ends. ***'] : []),
                                'Could not walk back to Catrox for the rest of your gear. Stopping repair.',
                                *still_carrying,
                                "Once that is sorted out, run ;#{script_name} force to finish repairing and collect any tickets."])
        expect(UserVars.repair_timer_snap).to eq(last_repair)
      end
    end
  end

  # #8307: the command printed when a run stops is typed back in as it stands.
  # A town of two words must come back as one word, or its second word is
  # taken for a settings file and the re-run stops before it repairs.
  describe 'the re-run command, typed back in' do
    before do
      allow(DRCT).to receive(:walk_to) do |room|
        step("walk to #{room}")
        false
      end
    end

    let(:rerun_line) { /\AOnce that is sorted out, run ;#{Regexp.escape(script_name)} (.*) to finish repairing and collect any tickets\.\z/ }

    # The words of the re-run command the run printed.
    def rerun_words
      messages.last[rerun_line, 1]
    end

    {
      'a town of two words, quoted' => ['"Leth Deriel"', '"leth deriel" force', 'walk to 51797'],
      'a town of one word'          => ['shard', 'shard force', 'walk to 19270'],
      'no town'                     => ['', 'force', 'walk to 19093']
    }.each do |label, (words, printed, walk)|
      it "keeps #{label} as one word, and the command runs again" do
        expect { run_script(words) }.to raise_error(SystemExit)
        typed_back = rerun_words
        expect(typed_back).to eq(printed)

        messages.clear
        steps.clear
        expect { run_script(typed_back) }.to raise_error(SystemExit)
        expect(messages.grep(/Not a town|Could not identify town/)).to be_empty
        expect(steps).to include(walk)
        expect(rerun_words).to eq(printed)
      end
    end
  end

  describe 'a ticket the repairer says is not ready' do
    let(:gear) { [mortar] }

    before do
      game['give my stone.mortar to Catrox'] = [mortar_quote]
      game['give Catrox'] = [catrox_ticket]
      game['get my Catrox ticket'] = ['You get a Catrox ticket from inside your pack.', no_ticket]
      game['look at my first Catrox ticket'] = ['Looking at the Catrox ticket you see it is for a stone mortar.  You recall that your mortar should be ready any moment now.']
      game['look at my second Catrox ticket'] = ['I could not find what you were referring to.']
    end

    it 'waits 30 seconds and hands it in again once it is ready' do
      game['give my ticket to Catrox'] = ["That's not ready yet", 'takes your ticket']

      expect { run_script }.not_to raise_error
      expect(steps.last(8 + last_check.size)).to eq([
                                                      'get my Catrox ticket', 'walk to 19093',
                                                      'give my ticket to Catrox', 'pause 30', 'give my ticket to Catrox', 'empty hands',
                                                      'get my Catrox ticket', *last_check, 'sort auto head'
                                                    ])
      expect(messages).to be_empty
      expect(UserVars.repair_timer_snap).to be_within(5).of(Time.now)
    end

    # The deposit comes before the tickets, so it is already made.
    it 'stops after 40 waits (20 minutes), naming the ticket, and leaves the timer alone' do
      game['give my ticket to Catrox'] = ["That's not ready yet"] * 41

      expect { run_script }.to raise_error(SystemExit)
      expect(steps.count('give my ticket to Catrox')).to eq(41)
      expect(steps.count('pause 30')).to eq(40)
      expect(steps).to include('deposit all but 3 copper in Crossing')
      expect(steps.last(2)).to eq(['look at my first Catrox ticket', 'look at my second Catrox ticket'])
      expect(steps).not_to include('sort auto head')
      expect(stop_messages).to eq([
                                    'Your Catrox ticket was still not ready after 20 minutes. Stopping repair.',
                                    'Still carrying Catrox ticket for stone mortar.',
                                    "Once that is sorted out, run ;#{script_name} force to finish repairing and collect any tickets."
                                  ])
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end
  end

  describe 'a walk to the repairer that fails' do
    before do
      allow(DRCT).to receive(:walk_to) do |room|
        step("walk to #{room}")
        false
      end
      game['get my Catrox ticket'] = [no_ticket]
      game['look at my first Catrox ticket'] = ['I could not find what you were referring to.']
    end

    # The repairer it could not reach is not collected from (walking there again
    # would fail too, and a GIVE to someone not there hid this message, review of
    # #8284); its tickets are named among those carried.
    it 'hands nothing in, does not collect at the repairer it could not reach, and stops naming every item not handed in' do
      expect { run_script }.to raise_error(SystemExit)

      expect(steps).to eq([
                            'wear standard set', 'empty hands',
                            'withdraw 20000 copper in Crossing',
                            'walk to 19093',
                            *stop_check,
                            'look at my first Catrox ticket'
                          ])
      expect(messages).to eq([
                               'Could not walk to Catrox (room 19093); not handed in: stone.mortar, mail.hauberk. Stopping repair.',
                               "Once that is sorted out, run ;#{script_name} force to finish repairing and collect any tickets."
                             ])
    end

    it 'keeps the coin on hand (no deposit) and leaves the timer alone, so the next run tries again' do
      expect { run_script }.to raise_error(SystemExit)
      expect(steps.grep(/deposit/)).to be_empty
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end
  end

  # Every Catrox ticket is collected, and one can be for a tool a `;repair
  # forging drop_off` or taskmaster (task_repair_by: town) left. Its name in
  # hand ('steel tongs', 'bellows') runs on past the default forging_tools
  # entries ('tong', 'bellow'), as the game's parser allows, and it goes where
  # the crafting scripts look for it, not to the STOW container (issue #8309).
  describe 'tickets for forging tools an earlier drop_off left' do
    let(:gear) { [shield] }
    let(:returned_items) { ['steel tongs', 'bellows'] }

    before do
      setup.merge!(crafting_container: 'duffel bag', forging_tools: ['bellow', 'diagonal-peen hammer', 'shovel', 'tong'])
      game['get my Catrox ticket'] = ['You get a Catrox ticket from inside your pack.', 'You get a Catrox ticket from inside your pack.', no_ticket]
      game['give my ticket to Catrox'] = ['takes your ticket', 'takes your ticket']
      allow(DRCI).to receive(:put_away_item?) do |item, container|
        step("put #{item} in #{container}")
        $right_hand = nil
        true
      end
      allow(DRCC).to receive(:stow_crafting_item) do |item, bag, belt|
        step(belt ? "tie #{item} to #{belt['name']}" : "crafting-stow #{item} in #{bag}")
        $right_hand = nil
        true
      end
    end

    # The steps from the first ticket on: the run's opening empty hands is not the put-away.
    def after_first_ticket
      steps.drop_while { |text| text != 'get my Catrox ticket' }
    end

    let(:collected) do
      [
        'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'put tong in duffel bag',
        'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'put bellow in duffel bag',
        'get my Catrox ticket'
      ]
    end

    it 'puts each in the crafting container by its forging_tools entry, with no belt set' do
      expect { run_script('force') }.not_to raise_error

      expect(after_first_ticket).to eq(collected + [*last_check, 'sort auto head'])
    end

    it 'ties each to the forging belt whose entry names it' do
      setup[:forging_belt] = { 'name' => 'tool belt', 'items' => ['tong', 'bellow'] }

      expect { run_script('force') }.not_to raise_error

      expect(after_first_ticket).to eq(
        [
          'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'tie tong to tool belt',
          'get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'tie bellow to tool belt',
          'get my Catrox ticket', *last_check, 'sort auto head'
        ]
      )
    end

    # A ticket a stopped ;repair "<mining_implement>" left (mining-buddy):
    # the implement goes where mining-buddy keeps it, as lich-5's crafting
    # stow puts it (forging_belt, else the crafting container).
    it 'puts mining_implement back as mining-buddy keeps it' do
      setup[:mining_implement] = 'pickaxe'
      returned_items.replace(['steel pickaxe'])
      game['give my ticket to Catrox'] = ['takes your ticket']
      game['get my Catrox ticket'] = ['You get a Catrox ticket from inside your pack.', no_ticket]

      expect { run_script('force') }.not_to raise_error

      expect(after_first_ticket).to eq(['get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'crafting-stow pickaxe in duffel bag', 'get my Catrox ticket', *last_check, 'sort auto head'])
    end

    # The stone mortar is gear, and alchemy_tools names a mortar too: gear wins.
    it 'still leaves a returned gear item to the gear settings, though a tool setting names it too' do
      gear << mortar
      mortar.skip_repair = true
      setup[:alchemy_tools] = ['mortar']
      returned_items.replace(['stone mortar'])
      game['give my ticket to Catrox'] = ['takes your ticket']
      game['get my Catrox ticket'] = ['You get a Catrox ticket from inside your pack.', no_ticket]

      expect { run_script('force') }.not_to raise_error

      expect(after_first_ticket).to eq(['get my Catrox ticket', 'walk to 19093', 'give my ticket to Catrox', 'empty hands', 'get my Catrox ticket', *last_check, 'sort auto head'])
    end
  end
end
