require_relative 'spec_helper'

load_lic_class('crossing-repair.lic', 'CrossingRepair')

# crossing-repair is a shim now: every run prints a deprecation notice, then
# runs ;repair with the very words it was given and waits for it to finish.
# What ;repair does with those words is pinned in repair_spec (its default-use
# examples are the ones this spec ran against crossing-repair before).
RSpec.describe CrossingRepair do
  let(:shim) { CrossingRepair.allocate }
  let(:messages) { [] }
  let(:exit_hooks) { [] }
  # Each call to DRC.wait_for_script_to_complete: [script, words].
  let(:waited_on) { [] }

  # The notice every run prints, before ;repair starts.
  let(:notice) do
    [
      '*** crossing-repair is deprecated and will be removed on 2027-03-31. ***',
      '*** Use ;repair instead: it takes the same words (a town, force, debug, settings-file names). ***',
      "*** In your settings, change '- crossing-repair' to '- repair' in t2 training lists, ***",
      "*** and 'crossing-repair Crossing task' to 'repair Crossing task' in t2 task profiles. ***",
      '*** Any other list of script names that holds crossing-repair (tome passive_scripts, for one) wants repair. ***'
    ]
  end

  before do
    allow(DRC).to receive(:message) { |*args| messages << args }
    allow(DRC).to receive(:wait_for_script_to_complete) { |name, words| waited_on << [name, words] }
    allow(shim).to receive(:before_dying) { |&hook| exit_hooks << hook }
  end

  # The script ends (finished, or killed by t2 or by hand): Lich runs the before_dying hooks.
  def script_ends
    exit_hooks.each(&:call)
  end

  # The words a script sees in Lich's `variable` when it is started with this line.
  def started_with(line)
    $script_vars = ArgParserModel.script_vars(line)
  end

  describe 'the notice' do
    it 'prints every line in bold (DRC.message), then the ;repair it runs' do
      shim.run(['force'])

      expect(messages).to eq([*notice, '*** Running ;repair force now. ***'].map { |line| [line] })
    end

    it 'names no words when it was given none' do
      shim.run([])

      expect(messages.last).to eq(['*** Running ;repair now. ***'])
    end

    it 'quotes a word that holds a space, as ;repair needs it typed' do
      shim.run(['Leth Deriel', 'force'])

      expect(messages.last).to eq(['*** Running ;repair "Leth Deriel" force now. ***'])
    end

    it 'takes the removal date from one constant' do
      expect(CrossingRepair::REMOVAL_DATE).to eq('2027-03-31')
      shim.run([])

      expect(messages.first.first).to include(CrossingRepair::REMOVAL_DATE)
    end

    it 'is printed before ;repair starts' do
      allow(DRC).to receive(:wait_for_script_to_complete) { messages << [:repair_started] }
      shim.run([])

      expect(messages.last).to eq([:repair_started])
      expect(messages.size).to eq(notice.size + 2)
    end
  end

  describe 'running ;repair' do
    it 'waits for ;repair to finish (training-manager and t2 wait on crossing-repair)' do
      allow(shim).to receive(:start_script)
      shim.run(['force'])

      expect(waited_on).to eq([['repair', ['force']]])
      expect(shim).not_to have_received(:start_script)
    end

    # The words as Lich splits the command line, quotes taken off; lich-5's
    # DRC.wait_for_script_to_complete puts quotes back around a word with a space.
    {
      ''                            => [],                     # training-manager, or by hand
      'force'                       => ['force'],              # training-manager every repair_every hunts
      'shard'                       => ['shard'],              # by hand, with a town
      'Crossing task'               => %w[Crossing task],      # t2 task profiles
      'Crossing force_repair debug' => %w[Crossing force_repair debug],
      '"Leth Deriel" force'         => ['Leth Deriel', 'force']
    }.each do |line, words|
      it "passes `#{line}` to ;repair word for word, case kept" do
        started_with(line)
        allow_any_instance_of(CrossingRepair).to receive(:before_dying)

        run_lic_entry('crossing-repair.lic', 'CrossingRepair')

        expect(waited_on).to eq([['repair', words]])
      end
    end

    it "gives ;repair the words training-manager gave crossing-repair, once Lich has split them again" do
      $script_vars = ArgParserModel.caller_vars(['force'])
      allow_any_instance_of(CrossingRepair).to receive(:before_dying)

      run_lic_entry('crossing-repair.lic', 'CrossingRepair')

      expect(ArgParserModel.caller_vars(waited_on.first.last)).to eq(ArgParserModel.caller_vars(['force']))
    end

    it 'gives ;repair a quoted town back as one word' do
      words = ['Leth Deriel', 'task']
      shim.run(words)

      expect(ArgParserModel.caller_vars(waited_on.first.last).drop(1)).to eq(words)
    end

    it 'does not parse or check the words itself: ;repair does' do
      allow(shim).to receive(:parse_args)
      allow(shim).to receive(:get_settings)
      shim.run(%w[Crosing tsak])

      expect(shim).not_to have_received(:parse_args)
      expect(shim).not_to have_received(:get_settings)
      expect(waited_on).to eq([['repair', %w[Crosing tsak]]])
    end
  end

  describe 'when it ends' do
    it 'stops ;repair when it is killed while ;repair runs (t2 shutdown or ;kill crossing-repair)' do
      allow(DRC).to receive(:wait_for_script_to_complete) do
        $running_scripts << 'repair'
        script_ends # killed mid-wait: Lich runs the hooks
      end

      shim.run(['force'])

      expect($stopped_scripts).to eq(['repair'])
    end

    it 'stops nothing once ;repair has finished' do
      shim.run([])
      $running_scripts << 'repair' # a later ;repair, not this one
      script_ends

      expect($stopped_scripts).to be_empty
    end

    it 'stops nothing when killed after ;repair has already ended' do
      allow(DRC).to receive(:wait_for_script_to_complete) { script_ends }

      shim.run([])

      expect($stopped_scripts).to be_empty
    end

    it 'leaves a performance script alone (;repair stops the one it started)' do
      shim.run([])
      $running_scripts << 'performance'
      script_ends

      expect($stopped_scripts).to be_empty
    end
  end

  describe 'when ;repair is already running' do
    before { $running_scripts << 'repair' }

    it 'prints the notice, says so, and starts no other ;repair' do
      shim.run(['force'])

      expect(messages).to eq([*notice, '*** ;repair is already running, so crossing-repair starts no other. ***'].map { |line| [line] })
      expect(waited_on).to be_empty
    end

    it 'does not stop that ;repair when it ends' do
      shim.run([])
      script_ends

      expect($stopped_scripts).to be_empty
    end
  end
end
