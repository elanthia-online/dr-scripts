require 'spec_helper'

# Regression coverage for issue #7529: an offhand thrown weapon whose strike
# shatters a limb resolves without the game ever printing a 'roundtime' line, so
# the old AttackProcess#attack_thrown bput (which matched only 'roundtime' and
# 'What are you trying to') stalled for its full timeout before giving up.
# attack_thrown now also matches the throw's own success text ("you lob/throw/
# hurl ...") so it returns as soon as the attack resolves and lets waitrt? handle
# the actual roundtime from XML.
describe 'AttackProcess#attack_thrown' do
  before(:all) do
    load_lic_module('combat-trainer.lic', 'CTGameLine')
    load_lic_module('combat-trainer.lic', 'CTTargets')
    load_lic_class('combat-trainer.lic', 'AttackProcess')
    load_lic_module('combat-trainer.lic', 'CTItemNames')
  end

  # The exact strike line from issue #7529 - a limb-shatter lob with no roundtime
  # text anywhere in the game output. Note the combat-maneuver prefix means the
  # verb phrase is mid-line, not anchored at the start.
  let(:throw_line_7529) do
    '< Driving in with exacting precision, you lob a small cast-iron ' \
      'frying pan with a whitleather-wrapped handle at a grey clay mage.'
  end

  let(:attack_process) { AttackProcess.allocate }

  # game_state is a GameState instance at runtime, but load_lic_class only loads
  # AttackProcess, so the constant is unavailable for a verifying double here.
  def build_game_state(verb:, offhand:)
    double('game_state',
           thrown_attack_verb: verb,
           offhand?: offhand,
           ignored_npcs: [],
           weapon_name: 'frying pan',
           thrown_retrieve_verb: 'get my frying pan',
           action_taken: :action_taken)
  end

  before do
    # The throw names a live creature by id, last; the id is a fixture.
    Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(46502818, 'mage', 'grey clay mage')])
    # The retrieve step's bput returns a benign "picked it up" outcome.
    allow(DRC).to receive(:bput).and_return('You pick up')
  end

  # Capture the matcher list attack_thrown hands to bput for the *attack* command.
  def attack_matchers_for(command)
    captured = nil
    allow(DRC).to receive(:bput) do |cmd, *matchers|
      captured = matchers if cmd == command
      'You pick up'
    end
    yield
    captured
  end

  it 'matches the throw success line from #7529 even when no roundtime is printed' do
    matchers = attack_matchers_for('lob left #46502818') do
      attack_process.send(:attack_thrown, build_game_state(verb: 'lob', offhand: true))
    end

    expect(matchers).not_to be_nil
    expect(matchers).to include('roundtime') # existing behavior preserved
    matched_success = matchers.any? { |m| m.is_a?(Regexp) && throw_line_7529 =~ m }
    expect(matched_success).to be(true)
  end

  # thrown_attack_verb can emit lob (weak/lodging), throw (normal), hurl (bonded),
  # or a custom attack_override; each echoes "you <verb> ...", so the success match
  # is derived from the verb rather than hard-coded.
  { 'lob' => 'you lob a pan at a mage', 'throw' => 'you throw a pan at a mage',
    'hurl' => 'you hurl a pan at a mage' }.each do |verb, success_line|
    it "matches the '#{verb}' success text for a mainhand throw" do
      matchers = attack_matchers_for("#{verb} #46502818") do
        attack_process.send(:attack_thrown, build_game_state(verb: verb, offhand: false))
      end

      matched_success = matchers.any? { |m| m.is_a?(Regexp) && success_line =~ m }
      expect(matched_success).to be(true)
    end
  end

  it 'returns action_taken for the attack' do
    result = attack_process.send(:attack_thrown, build_game_state(verb: 'lob', offhand: true))
    expect(result).to eq(:action_taken)
  end
end

# A 'blades' thrown weapon is gathered with 'stow blade' before the retrieve: each send
# picks one blade up off the ground ("You pick up ... blade") until the game puts the set
# away ("You put your") or there is nothing to stow ("Stow what"). DRC.bput returns ''
# when no listed reply arrives within its timeout (a game reply the list doesn't know,
# or no reply), and the old loop resent 'stow blade' on every one of those, forever.
describe 'AttackProcess#attack_thrown with blades' do
  before(:all) do
    load_lic_module('combat-trainer.lic', 'CTGameLine')
    load_lic_module('combat-trainer.lic', 'CTTargets')
    load_lic_class('combat-trainer.lic', 'AttackProcess')
    load_lic_module('combat-trainer.lic', 'CTItemNames')
  end

  let(:attack_process) { AttackProcess.allocate }
  let(:game_state) do
    double('game_state',
           thrown_attack_verb: 'throw',
           offhand?: false,
           ignored_npcs: [],
           weapon_name: 'blades',
           thrown_retrieve_verb: 'get my blades',
           action_taken: :action_taken)
  end

  before do
    # The throw names a live creature by id, last; the id is a fixture.
    Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(46502818, 'moradu', 'jeol moradu')])
    allow(attack_process).to receive(:waitrt?)
    allow(DRC).to receive(:message)
  end

  # Feeds the scripted 'stow blade' replies in order (then '' for any further send) and
  # records every command sent. Like the real DRC.bput, a scripted line comes back only
  # when one of the patterns passed in matches it (case-insensitively, returning the
  # matched text); otherwise it returns '', as a timeout would. So dropping a pattern from
  # the 'stow blade' call turns those replies into timeouts. Raises at 50 'stow blade'
  # sends so an unbounded loop fails the example instead of hanging the suite. Runs
  # +throws+ thrown attacks on the same AttackProcess.
  def run_with_stow_replies(replies, throws: 1)
    sent = []
    allow(DRC).to receive(:bput) do |cmd, *matches|
      sent << cmd
      raise "unbounded: #{sent.count('stow blade')} 'stow blade' sends" if sent.count('stow blade') >= 50

      line = cmd == 'stow blade' ? (replies.shift || '') : 'You pick up'
      patterns = matches.flatten.map { |m| m.is_a?(Regexp) ? m : /#{m}/i }
      patterns.lazy.filter_map { |re| line.match(re) }.first.to_a.first || ''
    end
    result = nil
    throws.times { result = attack_process.send(:attack_thrown, game_state) }
    [sent, result]
  end

  it "stops sending 'stow blade' after 3 replies it does not recognise, and still retrieves" do
    sent, result = run_with_stow_replies([])

    expect(sent).to eq(['throw #46502818', 'stow blade', 'stow blade', 'stow blade', 'get my blades'])
    expect(result).to eq(:action_taken)
  end

  it 'says once why it stopped, naming the limit' do
    run_with_stow_replies([])

    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(/'stow blade' got no recognised reply 3 times/)
  end

  it 'picks up each blade and stops when the game puts them away, without a message' do
    sent, = run_with_stow_replies(['You pick up a steel blade', 'You pick up a steel blade',
                                   'You put your blades in your pouch'])

    expect(sent.count('stow blade')).to eq(3)
    expect(sent.last).to eq('get my blades')
    expect(DRC).not_to have_received(:message)
  end

  it "stops at once on 'Stow what'" do
    sent, = run_with_stow_replies(['Stow what?'])

    expect(sent).to eq(['throw #46502818', 'stow blade', 'get my blades'])
  end

  it 'does not count pick-ups against the cap: two unrecognised replies among pick-ups still finish' do
    sent, = run_with_stow_replies(['', 'You pick up a steel blade', '', 'You pick up a steel blade',
                                   'You put your blades in your pouch'])

    expect(sent.count('stow blade')).to eq(5)
    expect(DRC).not_to have_received(:message)
  end

  it 'gives up on the third unrecognised reply even when pick-ups come between them' do
    sent, = run_with_stow_replies(['', 'You pick up a steel blade', '', 'You pick up a steel blade', '',
                                   'You put your blades in your pouch'])

    expect(sent.count('stow blade')).to eq(5)
    expect(DRC).to have_received(:message).once
  end

  it 'keeps picking up while every reply is a pick-up (one per blade on the ground)' do
    sent, = run_with_stow_replies(Array.new(12, 'You pick up a steel blade') + ['You put your blades in your pouch'])

    expect(sent.count('stow blade')).to eq(13)
    expect(DRC).not_to have_received(:message)
  end

  it "stops after 20 'stow blade' sends when every reply is a pick-up, says why, and still retrieves" do
    sent, result = run_with_stow_replies(Array.new(60, 'You pick up a steel blade'))

    expect(sent.count('stow blade')).to eq(20)
    expect(sent.last).to eq('get my blades')
    expect(result).to eq(:action_taken)
    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(/'stow blade' sent 20 times without the blades being put away/)
  end

  it "stops at once on a lowercase 'stow what?' (bput matches case-insensitively)" do
    sent, = run_with_stow_replies(['stow what?'])

    expect(sent).to eq(['throw #46502818', 'stow blade', 'get my blades'])
    expect(DRC).not_to have_received(:message)
  end

  it 'does not count a lowercase pick-up as unrecognised' do
    sent, = run_with_stow_replies(['', 'you pick up a steel blade', '', 'You put your blades in your pouch'])

    expect(sent.count('stow blade')).to eq(4)
    expect(DRC).not_to have_received(:message)
  end

  it "gives up for the run: a later throw skips 'stow blade', goes straight to the retrieve, and says nothing more" do
    sent, result = run_with_stow_replies([], throws: 2)

    expect(sent).to eq(['throw #46502818', 'stow blade', 'stow blade', 'stow blade', 'get my blades',
                        'throw #46502818', 'get my blades'])
    expect(result).to eq(:action_taken)
    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(/skipping 'stow blade' for the rest of this run/)
  end

  it "gives up for the run after the send cap too" do
    sent, = run_with_stow_replies(Array.new(60, 'You pick up a steel blade'), throws: 2)

    expect(sent.count('stow blade')).to eq(20)
    expect(sent.last(2)).to eq(['throw #46502818', 'get my blades'])
    expect(DRC).to have_received(:message).once
  end

  it "keeps gathering on every throw while 'stow blade' works" do
    sent, = run_with_stow_replies(['You pick up a steel blade', 'You put your blades in your pouch',
                                   'You pick up a steel blade', 'You put your blades in your pouch'], throws: 2)

    expect(sent).to eq(['throw #46502818', 'stow blade', 'stow blade', 'get my blades',
                        'throw #46502818', 'stow blade', 'stow blade', 'get my blades'])
    expect(DRC).not_to have_received(:message)
  end

  it "does not send 'stow blade' for a weapon not named blades" do
    allow(game_state).to receive(:weapon_name).and_return('throwing blade')

    sent, = run_with_stow_replies([])

    expect(sent).not_to include('stow blade')
  end
end

describe 'TrainerProcess#execute with Herbs' do
  before(:all) do
    load_lic_module('combat-trainer.lic', 'CTGameLine')
    load_lic_module('combat-trainer.lic', 'CTTargets')
    load_lic_class('combat-trainer.lic', 'TrainerProcess')
    load_lic_module('combat-trainer.lic', 'CTChildScript')
  end

  let(:trainer_process) { TrainerProcess.allocate }
  let(:game_state) do
    double('game_state',
           danger: false,
           npcs: [],
           sheath_whirlwind_offhand: nil,
           wield_whirlwind_offhand: nil)
  end

  before do
    allow(trainer_process).to receive(:select_ability).with(game_state).and_return('Herbs')
    allow(trainer_process).to receive(:waitrt?)
  end

  context 'when combat_trainer_use_remedies is false or nil' do
    it 'calls heal-remedy with quick when hands are allowed' do
      trainer_process.instance_variable_set(:@combat_trainer_use_remedies, false)
      trainer_process.instance_variable_set(:@combat_trainer_herbs_allowhands, true)

      expect(Script).to receive(:start_child).with('heal-remedy', 'quick')
      trainer_process.execute(game_state)
    end

    it 'calls heal-remedy with quick and nohands when enemies are present and hands are not allowed' do
      trainer_process.instance_variable_set(:@combat_trainer_use_remedies, false)
      trainer_process.instance_variable_set(:@combat_trainer_herbs_allowhands, false)
      allow(game_state).to receive(:npcs).and_return(['rock troll'])

      expect(Script).to receive(:start_child).with('heal-remedy', 'quick nohands')
      trainer_process.execute(game_state)
    end
  end

  context 'when combat_trainer_use_remedies is true' do
    it 'passes override to heal-remedy when hands are allowed' do
      trainer_process.instance_variable_set(:@combat_trainer_use_remedies, true)
      trainer_process.instance_variable_set(:@combat_trainer_herbs_allowhands, true)

      expect(Script).to receive(:start_child).with('heal-remedy', 'quick override')
      trainer_process.execute(game_state)
    end

    it 'passes both override and nohands when enemies are present and hands are not allowed' do
      trainer_process.instance_variable_set(:@combat_trainer_use_remedies, true)
      trainer_process.instance_variable_set(:@combat_trainer_herbs_allowhands, false)
      allow(game_state).to receive(:npcs).and_return(['rock troll'])

      expect(Script).to receive(:start_child).with('heal-remedy', 'quick override nohands')
      trainer_process.execute(game_state)
    end
  end
end
