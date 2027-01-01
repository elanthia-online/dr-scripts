# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

# Stub modules
class CharacterValidator
  def initialize(*_args); end
  def in_game?(_name); false; end
end unless defined?(CharacterValidator)

class UserVars
  def self.safe_room_debug
    false
  end
end unless defined?(UserVars)

load_lic_class('safe-room.lic', 'SafeRoom')

RSpec.describe SafeRoom do
  before(:each) do
    reset_data
    $bleeding = false
    $started_scripts = []
    $stopped_scripts = []
    allow(DRC).to receive(:bput).and_return('Roundtime')
    allow(DRC).to receive(:left_hand).and_return(nil)
    allow(DRC).to receive(:right_hand).and_return(nil)
    allow(DRC).to receive(:release_invisibility)
    allow(DRC).to receive(:fix_standing)
    allow(DRC).to receive(:beep)
    allow(DRCH).to receive(:check_health).and_return({ 'wounds' => {}, 'poisoned' => false })
    allow(DRCT).to receive(:walk_to)
    allow(DRCT).to receive(:sort_destinations) { |ids| ids }
  end

  def build_instance(**overrides)
    instance = SafeRoom.allocate
    defaults = {
      health_threshold: 0,
      performance_while_healing: false,
      stop_performance_after_heal: false,
      tome_while_healing: false,
      stop_tome_after_heal: false,
      plant_adjectives: [],
      plant_nouns: [],
      adjectives_regex: Regexp.union([]),
      noun_regex: Regexp.union([]),
      plant_regex: /(?!)/,
      validator: CharacterValidator.new
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  def drain_sent_messages
    messages = []
    messages << $sent_messages.pop until $sent_messages.empty?
    messages
  end

  # ---------------------------------------------------------------------------
  # need_healing?
  # ---------------------------------------------------------------------------

  describe '#need_healing?' do
    context 'when character has no wounds and is not bleeding' do
      it 'returns false' do
        instance = build_instance
        expect(instance.send(:need_healing?)).to be false
      end
    end

    context 'when character is bleeding' do
      it 'returns true regardless of wounds' do
        instance = build_instance
        $bleeding = true
        expect(instance.send(:need_healing?)).to be true
      end

      it 'short-circuits before wound scoring even when also poisoned and wounded' do
        instance = build_instance
        $bleeding = true
        allow(DRCH).to receive(:check_health).and_return({
          'wounds'   => { 3 => ['right arm', 'left leg'] },
          'poisoned' => true
        })
        # Should return true from the bleeding check, never reaching wound scoring
        expect(instance.send(:need_healing?)).to be true
      end
    end

    context 'when character is poisoned' do
      it 'returns true when Devour is not active' do
        instance = build_instance
        allow(DRCH).to receive(:check_health).and_return({ 'wounds' => {}, 'poisoned' => true })
        expect(instance.send(:need_healing?)).to be true
      end

      it 'returns false when Devour is active and no wounds present' do
        instance = build_instance
        allow(DRCH).to receive(:check_health).and_return({ 'wounds' => {}, 'poisoned' => true })
        DRSpells._set_active_spells({ 'Devour' => true })
        expect(instance.send(:need_healing?)).to be false
      end

      it 'falls through to wound scoring when Devour is active but wounds exist' do
        instance = build_instance(health_threshold: 0)
        allow(DRCH).to receive(:check_health).and_return({
          'wounds'   => { 2 => ['right arm'] },
          'poisoned' => true
        })
        DRSpells._set_active_spells({ 'Devour' => true })
        # Poison ignored (Devour active), falls to wound scoring: 4 > 0
        expect(instance.send(:need_healing?)).to be true
      end
    end

    context 'when character has wounds' do
      it 'returns true when wound score exceeds threshold' do
        instance = build_instance(health_threshold: 3)
        # severity 2, 1 wound = 2^2 * 1 = 4 > 3
        allow(DRCH).to receive(:check_health).and_return({
          'wounds'   => { 2 => ['right arm'] },
          'poisoned' => false
        })
        expect(instance.send(:need_healing?)).to be true
      end

      it 'returns false when wound score is below threshold' do
        instance = build_instance(health_threshold: 10)
        # severity 1, 1 wound = 1^2 * 1 = 1 < 10
        allow(DRCH).to receive(:check_health).and_return({
          'wounds'   => { 1 => ['right arm'] },
          'poisoned' => false
        })
        expect(instance.send(:need_healing?)).to be false
      end

      it 'returns false when wound score exactly equals threshold (boundary: > not >=)' do
        instance = build_instance(health_threshold: 4)
        # severity 2, 1 wound = 2^2 * 1 = 4, threshold 4, 4 > 4 is false
        allow(DRCH).to receive(:check_health).and_return({
          'wounds'   => { 2 => ['right arm'] },
          'poisoned' => false
        })
        expect(instance.send(:need_healing?)).to be false
      end

      it 'accumulates score across multiple wound severities' do
        instance = build_instance(health_threshold: 18)
        # severity 3 with 2 wounds = 9 * 2 = 18
        # severity 1 with 1 wound  = 1 * 1 = 1
        # total = 19 > 18
        allow(DRCH).to receive(:check_health).and_return({
          'wounds'   => { 3 => ['right arm', 'left leg'], 1 => ['head'] },
          'poisoned' => false
        })
        expect(instance.send(:need_healing?)).to be true
      end
    end

    context 'when health data is malformed' do
      it 'raises NoMethodError when wounds hash is nil' do
        instance = build_instance
        allow(DRCH).to receive(:check_health).and_return({ 'wounds' => nil, 'poisoned' => false })
        expect { instance.send(:need_healing?) }.to raise_error(NoMethodError)
      end

      it 'raises when health_threshold is nil and wounds exist' do
        instance = build_instance(health_threshold: nil)
        allow(DRCH).to receive(:check_health).and_return({
          'wounds'   => { 1 => ['head'] },
          'poisoned' => false
        })
        expect { instance.send(:need_healing?) }.to raise_error(ArgumentError)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # use_pc_empath?
  # ---------------------------------------------------------------------------

  describe '#use_pc_empath?' do
    let(:empath) { { 'name' => 'Healer', 'id' => 123 } }

    # -- guard clauses -------------------------------------------------------

    context 'guard clauses' do
      it 'returns false when empath has no id' do
        instance = build_instance
        expect(instance.send(:use_pc_empath?, { 'name' => 'Healer' })).to be false
      end

      it 'returns false when empath has no name' do
        instance = build_instance
        expect(instance.send(:use_pc_empath?, { 'id' => 123 })).to be false
      end

      it 'proceeds when empath id is 0 (0 is truthy in Ruby)' do
        instance = build_instance
        DRRoom.pcs = ['Healer']
        DRRoom.room_objs = []
        allow(instance).to receive(:need_healing?).and_return(false)

        result = instance.send(:use_pc_empath?, { 'name' => 'Healer', 'id' => 0 })
        expect(result).to be true
      end

      it 'proceeds when empath name is empty string (truthy but degenerate)' do
        instance = build_instance
        DRRoom.pcs = ['']
        DRRoom.room_objs = []
        allow(instance).to receive(:need_healing?).and_return(false)

        result = instance.send(:use_pc_empath?, { 'name' => '', 'id' => 123 })
        expect(result).to be true
      end
    end

    # -- empath not present --------------------------------------------------

    context 'when empath is not in room and no plant is present' do
      it 'returns false' do
        instance = build_instance
        DRRoom.pcs = []
        DRRoom.room_objs = []
        expect(instance.send(:use_pc_empath?, empath)).to be false
      end
    end

    # -- empath present, healthy character -----------------------------------

    context 'when empath is present and character does not need healing' do
      it 'returns true without requesting healing' do
        instance = build_instance
        DRRoom.pcs = ['Healer']
        DRRoom.room_objs = []
        allow(instance).to receive(:need_healing?).and_return(false)

        result = instance.send(:use_pc_empath?, empath)

        expect(result).to be true
        expect(drain_sent_messages).not_to include(a_string_matching(/whisper/))
      end
    end

    # -- empath present, character needs healing -----------------------------

    context 'when empath is present and character needs healing' do
      before do
        DRRoom.pcs = ['Healer']
        DRRoom.room_objs = []
      end

      it 'whispers heal and listens to the empath' do
        instance = build_instance
        allow(instance).to receive(:need_healing?).and_return(true, false, false)

        instance.send(:use_pc_empath?, empath)

        sent = drain_sent_messages
        expect(sent).to include('whisper Healer heal')
        expect(sent).to include('listen to Healer')
      end

      it 'uses custom start_heal_action when configured' do
        instance = build_instance
        custom_empath = empath.merge('start_heal_action' => 'say heal me please')
        allow(instance).to receive(:need_healing?).and_return(true, false, false)

        instance.send(:use_pc_empath?, custom_empath)

        sent = drain_sent_messages
        expect(sent).to include('say heal me please')
        expect(sent).not_to include(a_string_matching(/whisper/))
      end

      it 'uses custom done_healing_matches when configured' do
        instance = build_instance
        custom_empath = empath.merge('done_healing_matches' => ['Custom done message'])
        allow(instance).to receive(:need_healing?).and_return(true, false, false)

        instance.send(:use_pc_empath?, custom_empath)

        sent = drain_sent_messages
        expect(sent).to include('whisper Healer heal')
      end

      it 'uses default matchers when done_healing_matches is a non-Array truthy value' do
        instance = build_instance
        custom_empath = empath.merge('done_healing_matches' => 'not an array')
        allow(instance).to receive(:need_healing?).and_return(true, false, false)

        # Should not crash -- falls to else branch with defaults
        expect { instance.send(:use_pc_empath?, custom_empath) }.not_to raise_error
      end

      it 'runs full 24-iteration loop when done_healing_matches is empty array' do
        instance = build_instance
        custom_empath = empath.merge('done_healing_matches' => [])
        allow(instance).to receive(:need_healing?).and_return(true)

        pause_count = 0
        allow(instance).to receive(:pause) { pause_count += 1 }

        instance.send(:use_pc_empath?, custom_empath)

        # Empty array means no matchers -> flag can never fire -> full loop
        expect(pause_count).to eq(24)
      end

      it 'breaks wait loop early when healing is no longer needed' do
        instance = build_instance
        call_count = 0
        allow(instance).to receive(:need_healing?) do
          call_count += 1
          call_count <= 1 # true for guard check, false in loop
        end

        instance.send(:use_pc_empath?, empath)

        # Guard (1: true) + loop (2: false, breaks) + final return (3: false)
        expect(call_count).to eq(3)
      end

      it 'exits after 1 pause when doneheal fires on first iteration' do
        instance = build_instance
        allow(instance).to receive(:need_healing?).and_return(true)

        pause_count = 0
        allow(instance).to receive(:pause) do
          pause_count += 1
          # Simulate the empath responding during the first pause
          Flags['doneheal'] = true
        end

        instance.send(:use_pc_empath?, empath)

        expect(pause_count).to eq(1)
      end

      it 'returns false when all 24 iterations exhausted and still needs healing' do
        instance = build_instance
        allow(instance).to receive(:need_healing?).and_return(true)

        pause_count = 0
        allow(instance).to receive(:pause) { pause_count += 1 }

        result = instance.send(:use_pc_empath?, empath)

        expect(pause_count).to eq(24)
        expect(result).to be false
      end

      it 'returns false when healing regresses after loop exit' do
        instance = build_instance
        # Guard: true -> Loop: false (breaks) -> Final: true (!true = false)
        allow(instance).to receive(:need_healing?).and_return(true, false, true)

        result = instance.send(:use_pc_empath?, empath)

        expect(result).to be false
      end
    end

    # -- name comparison fix (empath['name'] not empath hash) ----------------

    context 'when empath is in the room and a healing plant is present' do
      it 'uses the PC empath branch instead of the plant branch' do
        instance = build_instance(
          plant_adjectives: ["vela'tohr"],
          plant_nouns: ['bloom'],
          adjectives_regex: /vela'tohr/,
          noun_regex: /bloom/,
          plant_regex: /vela'tohr bloom/
        )
        DRRoom.pcs = ['Healer']
        DRRoom.room_objs = ["a vela'tohr bloom"]
        allow(instance).to receive(:need_healing?).and_return(false)

        result = instance.send(:use_pc_empath?, empath)

        expect(result).to be true
        sent = drain_sent_messages
        expect(sent).not_to include(a_string_matching(/touch/))
      end
    end

    # -- plant path ----------------------------------------------------------

    context 'plant path' do
      let(:plant_instance) do
        build_instance(
          plant_adjectives: ["vela'tohr"],
          plant_nouns: ['bloom'],
          adjectives_regex: /vela'tohr/,
          noun_regex: /bloom/,
          plant_regex: /vela'tohr bloom/
        )
      end
      let(:absent_empath) { { 'name' => 'Absent', 'id' => 123 } }

      before do
        DRRoom.pcs = []
        DRRoom.room_objs = ["a vela'tohr bloom"]
      end

      it 'exits both loops when need_healing? returns false (prevents infinite re-touch)' do
        call_count = 0
        allow(plant_instance).to receive(:need_healing?) do
          call_count += 1
          call_count <= 2 # true for first 2 calls, false after
        end

        result = plant_instance.send(:use_pc_empath?, absent_empath)

        # Must terminate -- without the outer break, this would loop infinitely
        # touching the same plant over and over
        expect(result).to be true
        expect(call_count).to be < 10
      end

      it 'runs full 120-iteration inner loop when need_healing? stays true and doneheal never fires' do
        call_count = 0
        allow(plant_instance).to receive(:need_healing?) do
          call_count += 1
          # true for 120 inner loop calls, then false to break outer while
          call_count <= 120
        end

        pause_count = 0
        allow(plant_instance).to receive(:pause) { pause_count += 1 }

        result = plant_instance.send(:use_pc_empath?, absent_empath)

        # Inner loop ran all 120 iterations before need_healing? broke it
        expect(pause_count).to eq(120)
        # Method returned (outer loop exited via break unless need_healing?)
        expect(result).to be true
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Matchers only accept the game's own lines
  # ---------------------------------------------------------------------------

  # Feed a server line through the registered Flags matchers, the way
  # Lich's DRParser.check_events does for every downstream line.
  def deliver(line)
    Flags.matchers.each do |key, regexes|
      regexes.each do |regex|
        if (match = line.match(regex))
          Flags[key] = match
          break
        end
      end
    end
  end

  # Other players' text in the raw shapes Flags see: ESP, speech and whispers.
  def player_shapes(text, who: 'Mallory')
    [
      %([General][#{who}] "#{text}"),
      %(<pushStream id="thoughts"/>[General][#{who}] "#{text}"<popStream/>),
      %(#{who} says, "#{text}"),
      %(<preset id='speech'>#{who} says</preset>, "#{text}"),
      %(#{who} whispers, "#{text}"),
      %(<pushStream id="whispers"/><preset id="whisper">#{who} whispers,</preset> "#{text}")
    ]
  end

  describe 'NPC healer flags' do
    # Healer lines from the PRs that added each matcher (#1304, #2649, #3971 quote
    # the game) and from the healer's speech shape for the others.
    real_healer_lines = [
      'Dokt waves a large hand at you and says, "You look fine to me."',
      'Dokt gives you a quick glance and shakes his head.',
      'Quentin says, "Off with you, go have yourself a birthday party!"',
      'Fraethis says, "I sense you are well."',
      'Shalvard looks around and says, "Kindly leave, I have other patients."',
      'Arthianna says "Testchar, you look fine and healthy to me."',
      %(Srela says, "You're healthy.  A little rest and exercise and you'll be good as new."),
      'Yolesi says, "There is nothing I can do for you."',
      'Yolesi says, "Up and out!"',
      'Arthianna nudges you.  "What are you doing lying there with the wounded?" she grins.',
      'Gaktrhn says, "Come along.  Leave room for the others."',
      %(Quentin says, "I think you don't really need healing."),
      %(Yrisa reaches into a pocket and produces a bite-sized piece of cebi root and a similar amount of hisan salve.  Before you can even begin to protest, she says simply, "Medicine.  It's good for you.  Now move along, I can't do anything more for you now."),
      %(<preset id='speech'>Elys says</preset>, "You're in good enough shape, Testchar."),
      'Gaktrhn bends down as if to touch you, then waves you off.',
      'After a quick diagnosis, the healer waves you away.',
      'Kaiva crosses your name off the waiting list.',
      'The last of your wounds knit shut.'
    ]

    healer_texts = [
      'Dokt waves a large hand at you', 'Dokt gives you a quick glance', 'go have yourself a birthday party',
      'I hope you are well', 'I have other patients', 'Arthianna says "Testchar, you look fine and healthy to me."',
      'A little rest and exercise', 'There is nothing I can do for you', 'Up and out!',
      'What are you doing lying there with the wounded?', 'Come along.  Leave room for the others.',
      "I think you don't really need healing", "Now move along, I can't do anything more for you now",
      "You're in good enough shape, Testchar", 'Gaktrhn bends down as if to touch you', 'After a quick diagnosis',
      'Kaiva crosses your name off the waiting list',
      # The healer named inside another player's quote.
      'Quentin says, "go have yourself a birthday party"', 'Yolesi says, "Up and out!"',
      'Martyr Saedelthorp says, "you are well"', 'The apprentice Kaiva crosses your name off the waiting list'
    ]

    # Runs wait_for_healing and delivers heard[n] during the nth pause.
    # Returns how many pauses passed before the wait ended.
    def pauses_in_queue(heard)
      instance = build_instance
      instance.send(:add_npc_healer_flags)
      allow(Script).to receive(:running?).with('tendme').and_return(true)
      pauses = 0
      allow(instance).to receive(:pause) do
        pauses += 1
        raise 'wait_for_healing never ended' if pauses > 30

        Array(heard[pauses]).each { |line| deliver(line) }
      end
      instance.send(:wait_for_healing)
      pauses
    end

    real_healer_lines.each do |line|
      it "leaves the queue on the healer's line: #{line[0, 60]}" do
        expect(pauses_in_queue({ 1 => line })).to eq(1)
        expect($stopped_scripts).to include('tendme')
      end
    end

    # The game sometimes puts the healer's title before the name: the Crossing
    # hospital lists "Martyr Saedelthorp" and "the apprentice Kaiva", and Dokt
    # answers questions as "Bioalchemist Dokt" (Elanthipedia).
    titled_healer_lines = [
      'Martyr Saedelthorp says, "I sense you are well."',
      'The apprentice Kaiva crosses your name off the waiting list.',
      'Apprentice Kaiva crosses your name off the waiting list.',
      'Bioalchemist Dokt waves a large hand at you and says, "You look fine to me."',
      'Healer Adept Onsuwayo says, "Up and out!"',
      'Lady Atladene says, "There is nothing I can do for you."'
    ]

    titled_healer_lines.each do |line|
      it "leaves the queue on the healer's line with a title: #{line[0, 60]}" do
        expect(pauses_in_queue({ 1 => line })).to eq(1)
      end
    end

    # Another player addressing a titled healer: the healer's name follows the
    # player's name and verb, so it is not the healer's own line.
    [
      'Mallory asks Kaiva, "Am I up and out?"',
      'Mallory says to Martyr Saedelthorp, "I hope you are well."',
      'Mallory asks the apprentice Kaiva, "Have other patients?"'
    ].each do |line|
      it "stays in the queue when another player addresses a titled healer: #{line[0, 50]}" do
        expect(pauses_in_queue({ 1 => line, 3 => 'Kaiva crosses your name off the waiting list.' })).to eq(3)
      end
    end

    it 'leaves the queue on a healer line that starts with XML tags' do
      expect(pauses_in_queue({ 1 => '<pushBold/>Kaiva crosses your name off the waiting list.' })).to eq(1)
    end

    healer_texts.each do |text|
      it "stays in the queue when another player says, whispers or thinks: #{text[0, 50]}" do
        expect(pauses_in_queue({ 1 => player_shapes(text), 3 => 'Kaiva crosses your name off the waiting list.' })).to eq(3)
      end
    end

    it 'stays in the queue on a real ESP line that contains "you are well"' do
      esp = '<pushStream id="thoughts"/>[General][Harsh] "Hello Tishra, I love you too. I\'m always so happy to hear you thinking. I hope you are well"<popStream/>'
      expect(pauses_in_queue({ 1 => esp, 2 => 'Kaiva crosses your name off the waiting list.' })).to eq(2)
    end

    it 'stays in the queue on a room line that happens to contain "up and out"' do
      expect(pauses_in_queue({ 1 => 'Also here: Coup and Outlander Szaik.', 2 => 'Kaiva crosses your name off the waiting list.' })).to eq(2)
    end

    it 'stays in the queue when a healer line and another player\'s speech arrive in one server chunk' do
      chunk = "Quentin glances about.\nMallory says, \"go have yourself a birthday party\""
      expect(pauses_in_queue({ 1 => chunk, 2 => 'Kaiva crosses your name off the waiting list.' })).to eq(2)
    end

    it 'goes back into the queue when an orderly drags you away' do
      pauses_in_queue({ 1 => 'A burly orderly grabs your arm and drags you out of the room with him.',
                        2 => 'Kaiva crosses your name off the waiting list.' })
      expect($started_scripts.count { |name, *| name == 'tendme' }).to eq(2)
    end

    it 'does not restart the wait when another player says the drag message' do
      pauses_in_queue({ 1 => player_shapes('A burly orderly grabs you and drags you away') +
                             player_shapes('grabs your arm and drags you out with him'),
                        2 => 'Kaiva crosses your name off the waiting list.' })
      expect($started_scripts.count { |name, *| name == 'tendme' }).to eq(1)
    end

    it 'answers the idle warning with tdp' do
      pauses_in_queue({ 1 => 'YOU HAVE BEEN IDLE TOO LONG. PLEASE RESPOND.', 2 => 'Kaiva crosses your name off the waiting list.' })
      expect(drain_sent_messages).to include('tdp')
    end

    it 'does not send tdp when another player says the idle warning' do
      pauses_in_queue({ 1 => player_shapes('you have been idle too long'), 2 => 'Kaiva crosses your name off the waiting list.' })
      expect(drain_sent_messages).not_to include('tdp')
    end

    context "at Fang Cove's waiting list" do
      # Quoted from a game log. Nothing else follows the refusal, so the wait used to run forever.
      council_refusal = %(You start to join the list, but at unseen hand grips your shoulder...firmly.  "The Council doesn't allow Yrisa to work for free.  Your debts to Ilithi are great enough to be known to us.  Settle them, then seek her services."  Continuing with an inflection that wavers between sinister and sarcastic, "It'd be a real shame for you to meet your end while in debt.")
      yrisa_done = %(Yrisa reaches into a pocket and produces a bite-sized piece of cebi root and a similar amount of hisan salve.  Before you can even begin to protest, she says simply, "Medicine.  It's good for you.  Now move along, I can't do anything more for you now.")

      before { allow(Room).to receive(:current).and_return(Map.new(id: 8393, wayto: {})) }

      it 'joins the list and leaves when Yrisa is done' do
        expect(pauses_in_queue({ 1 => yrisa_done })).to eq(1)
        expect(drain_sent_messages).to eq(['join list'])
      end

      it 'stops waiting and says why when the Council turns you away for debt' do
        expect(pauses_in_queue({ 1 => council_refusal })).to eq(1)
        expect(drain_sent_messages).to eq(['join list'])
        expect($displayed_messages).to include("***STATUS*** The healer won't see you until your debt to Ilithi is paid; leaving unhealed.")
      end

      # Only the Ilithi refusal has been logged, so these swap other wording into it.
      { "Qi'Reshalia" => 'an apostrophe', 'Ilithi and Zoluren' => 'more than one province' }.each do |owed, shape|
        it "stops waiting when the province named has #{shape}" do
          expect(pauses_in_queue({ 1 => council_refusal.sub('Ilithi', owed) })).to eq(1)
          expect($displayed_messages).to include("***STATUS*** The healer won't see you until your debt to #{owed} is paid; leaving unhealed.")
        end
      end

      it 'stays on the list when another player repeats the refusal' do
        expect(pauses_in_queue({ 1 => player_shapes(council_refusal), 3 => yrisa_done })).to eq(3)
        expect($displayed_messages.grep(/won't see you/)).to be_empty
      end
    end
  end

  describe 'PC empath done-healing flag' do
    let(:empath) { { 'name' => 'Healer', 'id' => 123 } }

    before do
      DRRoom.pcs = ['Healer']
      DRRoom.room_objs = []
    end

    # Runs use_pc_empath? (still wounded throughout) and delivers `line` during
    # the first pause. Returns how many of the 24 pauses passed.
    def pauses_with_empath(line, empath_settings = empath)
      instance = build_instance
      allow(instance).to receive(:need_healing?).and_return(true)
      pauses = 0
      allow(instance).to receive(:pause) do
        pauses += 1
        Array(line).each { |l| deliver(l) } if pauses == 1
      end
      instance.send(:use_pc_empath?, empath_settings)
      pauses
    end

    [
      '<pushStream id="whispers"/><preset id="whisper">Healer whispers,</preset> "Done!"',
      '<popStream/><preset id="whisper">Healer whispers,</preset> "Done!"',
      'Healer whispers, "Done!"',
      'Healer says, "All set."',
      %(Healer says to you, "You're not even injured!"),
      %(Healer exclaims, "All better!"),
      %(<preset id='speech'>Healer says</preset>, "You're in good enough shape.")
    ].each do |line|
      it "stops waiting on the empath's line: #{line}" do
        expect(pauses_with_empath(line)).to eq(1)
      end
    end

    ['Done!', 'All set', "You're not even injured", 'in good enough shape', 'All better',
     'Healer whispers, "Done!"', 'Healer says, "All set."'].each do |text|
      it "keeps waiting when another player says, whispers or thinks: #{text}" do
        expect(pauses_with_empath(player_shapes(text))).to eq(24)
      end
    end

    it 'keeps waiting on a real ESP line that contains "all set"' do
      esp = '<pushStream id="thoughts"/>[General][Etasia] "mess is about all set "<popStream/>'
      expect(pauses_with_empath(esp)).to eq(24)
    end

    it "keeps waiting when the empath's line and another player's speech arrive in one server chunk" do
      expect(pauses_with_empath("Healer whispers to Bob.\nMallory says, \"Done!\"")).to eq(24)
    end

    it "keeps waiting on the empath's ESP (only whispers and speech count)" do
      expect(pauses_with_empath(player_shapes('Done!', who: 'Healer').first(2))).to eq(24)
    end

    context 'with custom done_healing_matches' do
      let(:custom) { empath.merge('done_healing_matches' => ['Custom done message', /nods to you/, /^Healer gives you a thumbs up/]) }

      [
        '<pushStream id="whispers"/><preset id="whisper">Healer whispers,</preset> "Custom done message"',
        'Healer nods to you.',
        'Healer gives you a thumbs up.'
      ].each do |line|
        it "stops waiting on the empath's line: #{line}" do
          expect(pauses_with_empath(line, custom)).to eq(1)
        end
      end

      it 'keeps waiting when another player says the custom message, even naming the empath' do
        lines = player_shapes('Custom done message') + player_shapes('Healer nods to you.') +
                ['Mallory nods to you.', 'Mallory gives you a thumbs up.']
        expect(pauses_with_empath(lines, custom)).to eq(24)
      end
    end
  end

  describe 'healing plant flag' do
    let(:plant_instance) do
      build_instance(plant_adjectives: ["vela'tohr"], plant_nouns: ['bloom'], adjectives_regex: /vela'tohr/,
                     noun_regex: /bloom/, plant_regex: /vela'tohr bloom/)
    end

    before do
      DRRoom.pcs = []
      DRRoom.room_objs = ["a vela'tohr bloom"]
    end

    # Delivers `line` during the first pause; wounds last for 3 more checks.
    # Returns how many times the plant was touched.
    def plant_touches(line)
      checks = 0
      allow(plant_instance).to receive(:need_healing?) { (checks += 1) <= 3 }
      pauses = 0
      allow(plant_instance).to receive(:pause) do
        pauses += 1
        Array(line).each { |l| deliver(l) } if pauses == 1
      end
      plant_instance.send(:use_pc_empath?, { 'name' => 'Absent', 'id' => 123 })
      drain_sent_messages.count { |m| m.start_with?('touch ') }
    end

    it 'touches the plant again when it has healed all it can' do
      expect(plant_touches("You sense that this particular vela'tohr bloom has healed all that it can.")).to eq(2)
    end

    it 'does not touch again when another player says the plant message' do
      text = "You sense that this particular vela'tohr bloom has healed all that it can"
      expect(plant_touches(player_shapes(text) + player_shapes("#{text}."))).to eq(1)
    end
  end

  # ---------------------------------------------------------------------------
  # use_pc_empaths?
  # ---------------------------------------------------------------------------

  describe '#use_pc_empaths?' do
    let(:settings) do
      OpenStruct.new(
        safe_room_tip_threshold: nil,
        safe_room_tip_amount: nil,
        hometown: 'Crossing'
      )
    end

    context 'with an empty empath list' do
      it 'returns false' do
        instance = build_instance
        expect(instance.send(:use_pc_empaths?, [], settings)).to be false
      end
    end

    # -- name matching -------------------------------------------------------

    context 'name matching' do
      before do
        allow(DRCM).to receive(:ensure_copper_on_hand)
      end

      it 'matches already-capitalized name in DRRoom.pcs' do
        instance = build_instance
        DRRoom.pcs = ['Healer']
        empath = { 'name' => 'Healer', 'id' => 123 }
        allow(instance).to receive(:use_pc_empath?).and_return(true)
        allow(instance).to receive(:tip)

        expect(instance.send(:use_pc_empaths?, [empath], settings)).to be true
      end

      it 'capitalizes lowercase name and matches' do
        instance = build_instance
        DRRoom.pcs = ['Healer']
        empath = { 'name' => 'healer', 'id' => 123 }
        allow(instance).to receive(:use_pc_empath?).and_return(true)
        allow(instance).to receive(:tip)

        expect(instance.send(:use_pc_empaths?, [empath], settings)).to be true
      end

      it 'capitalizes all-caps name to proper case' do
        instance = build_instance
        DRRoom.pcs = ['Healer']
        empath = { 'name' => 'HEALER', 'id' => 123 }
        allow(instance).to receive(:use_pc_empath?).and_return(true)
        allow(instance).to receive(:tip)

        # 'HEALER'.capitalize -> 'Healer'
        expect(instance.send(:use_pc_empaths?, [empath], settings)).to be true
      end

      it 'does not mutate the original empath name in the hash' do
        instance = build_instance
        DRRoom.pcs = ['Healer']
        empath = { 'name' => 'healer', 'id' => 123 }
        allow(instance).to receive(:use_pc_empath?).and_return(true)
        allow(instance).to receive(:tip)

        instance.send(:use_pc_empaths?, [empath], settings)

        # capitalize (not capitalize!) should leave the original unchanged
        expect(empath['name']).to eq('healer')
      end

      it 'matches EV name case-insensitively (upcase check)' do
        instance = build_instance
        DRRoom.pcs = []
        empath = { 'name' => 'EV', 'id' => 456 }
        allow(instance).to receive(:use_pc_empath?).and_return(true)
        allow(instance).to receive(:tip)

        expect(instance.send(:use_pc_empaths?, [empath], settings)).to be true
      end

      it 'matches lowercase ev via upcase comparison' do
        instance = build_instance
        DRRoom.pcs = []
        empath = { 'name' => 'ev', 'id' => 456 }
        allow(instance).to receive(:use_pc_empath?).and_return(true)
        allow(instance).to receive(:tip)

        expect(instance.send(:use_pc_empaths?, [empath], settings)).to be true
      end
    end

    # -- empath not found ----------------------------------------------------

    context 'when empath is not in room or in game' do
      it 'returns false' do
        instance = build_instance
        DRRoom.pcs = ['Otherperson']
        empath = { 'name' => 'Healer', 'id' => 123 }
        validator = instance.instance_variable_get(:@validator)
        allow(validator).to receive(:in_game?).with('Healer').and_return(false)

        expect(instance.send(:use_pc_empaths?, [empath], settings)).to be false
      end

      it 'proceeds via in_game? when empath is not in current room' do
        instance = build_instance
        DRRoom.pcs = ['Otherperson']
        empath = { 'name' => 'Healer', 'id' => 123 }
        validator = instance.instance_variable_get(:@validator)
        allow(validator).to receive(:in_game?).with('Healer').and_return(true)
        allow(instance).to receive(:use_pc_empath?).and_return(true)
        allow(instance).to receive(:tip)
        allow(DRCM).to receive(:ensure_copper_on_hand)

        expect(instance.send(:use_pc_empaths?, [empath], settings)).to be true
      end
    end

    # -- multiple empaths ----------------------------------------------------

    context 'with multiple empaths' do
      before do
        allow(DRCM).to receive(:ensure_copper_on_hand)
      end

      it 'tries second empath when first is not in room or game' do
        instance = build_instance
        DRRoom.pcs = ['Second']
        validator = instance.instance_variable_get(:@validator)
        allow(validator).to receive(:in_game?).and_return(false)

        first = { 'name' => 'First', 'id' => 100 }
        second = { 'name' => 'Second', 'id' => 200 }
        allow(instance).to receive(:use_pc_empath?).and_return(true)
        allow(instance).to receive(:tip)

        result = instance.send(:use_pc_empaths?, [first, second], settings)
        expect(result).to be true
      end

      it 'tries second empath when first use_pc_empath? returns false' do
        instance = build_instance
        DRRoom.pcs = %w[First Second]
        validator = instance.instance_variable_get(:@validator)
        allow(validator).to receive(:in_game?).and_return(false)

        first = { 'name' => 'First', 'id' => 100 }
        second = { 'name' => 'Second', 'id' => 200 }

        call_count = 0
        allow(instance).to receive(:use_pc_empath?) do
          call_count += 1
          call_count > 1 # first fails, second succeeds
        end
        allow(instance).to receive(:tip)

        result = instance.send(:use_pc_empaths?, [first, second], settings)
        expect(result).to be true
        expect(call_count).to eq(2)
      end

      it 'returns false when all empaths fail' do
        instance = build_instance
        DRRoom.pcs = %w[First Second]
        validator = instance.instance_variable_get(:@validator)
        allow(validator).to receive(:in_game?).and_return(false)

        first = { 'name' => 'First', 'id' => 100 }
        second = { 'name' => 'Second', 'id' => 200 }
        allow(instance).to receive(:use_pc_empath?).and_return(false)

        expect(instance.send(:use_pc_empaths?, [first, second], settings)).to be false
      end
    end
  end

  # ---------------------------------------------------------------------------
  # start_idle_activities
  # ---------------------------------------------------------------------------

  describe '#start_idle_activities' do
    it 'starts performance when configured and not already running' do
      instance = build_instance(performance_while_healing: true)
      $running_scripts = []

      instance.send(:start_idle_activities)

      expect($started_scripts.map(&:first)).to include('performance')
      expect(instance.instance_variable_get(:@stop_performance_after_heal)).to be true
    end

    it 'does not start performance when already running' do
      instance = build_instance(performance_while_healing: true)
      $running_scripts = ['performance']

      instance.send(:start_idle_activities)

      expect($started_scripts.map(&:first)).not_to include('performance')
    end

    it 'does not start performance when play script is running' do
      instance = build_instance(performance_while_healing: true)
      $running_scripts = ['play']

      instance.send(:start_idle_activities)

      expect($started_scripts.map(&:first)).not_to include('performance')
    end

    it 'starts tome when configured and not already running' do
      instance = build_instance(tome_while_healing: true)
      $running_scripts = []

      instance.send(:start_idle_activities)

      expect($started_scripts.map(&:first)).to include('tome')
      expect(instance.instance_variable_get(:@stop_tome_after_heal)).to be true
    end

    it 'does not start scripts when not configured' do
      instance = build_instance
      $running_scripts = []

      instance.send(:start_idle_activities)

      expect($started_scripts).to be_empty
    end

    it 'starts both performance and tome when both configured' do
      instance = build_instance(performance_while_healing: true, tome_while_healing: true)
      $running_scripts = []

      instance.send(:start_idle_activities)

      names = $started_scripts.map(&:first)
      expect(names).to include('performance')
      expect(names).to include('tome')
    end

    it 'is idempotent when called twice (does not double-start running scripts)' do
      instance = build_instance(performance_while_healing: true, tome_while_healing: true)
      $running_scripts = []

      instance.send(:start_idle_activities)
      # Simulate that scripts are now running
      $running_scripts = %w[performance tome]
      instance.send(:start_idle_activities)

      # Should only have been started once each
      perf_starts = $started_scripts.count { |s| s.first == 'performance' }
      tome_starts = $started_scripts.count { |s| s.first == 'tome' }
      expect(perf_starts).to eq(1)
      expect(tome_starts).to eq(1)
    end
  end

  # ---------------------------------------------------------------------------
  # stop_idle_activities
  # ---------------------------------------------------------------------------

  describe '#stop_idle_activities' do
    it 'stops performance when it was started by safe-room and is running' do
      instance = build_instance(stop_performance_after_heal: true)
      $running_scripts = ['performance']

      instance.send(:stop_idle_activities)

      expect($stopped_scripts).to include('performance')
    end

    it 'does not stop performance when it was not started by safe-room' do
      instance = build_instance(stop_performance_after_heal: false)
      $running_scripts = ['performance']

      instance.send(:stop_idle_activities)

      expect($stopped_scripts).not_to include('performance')
    end

    it 'does not call stop_script when flagged but script is not running' do
      instance = build_instance(stop_performance_after_heal: true, stop_tome_after_heal: true)
      $running_scripts = []

      instance.send(:stop_idle_activities)

      expect($stopped_scripts).to be_empty
    end

    it 'stops both when both are flagged and running' do
      instance = build_instance(stop_performance_after_heal: true, stop_tome_after_heal: true)
      $running_scripts = %w[performance tome]

      instance.send(:stop_idle_activities)

      expect($stopped_scripts).to include('performance')
      expect($stopped_scripts).to include('tome')
    end

    it 'stops tome when it was started by safe-room and is running' do
      instance = build_instance(stop_tome_after_heal: true)
      $running_scripts = ['tome']

      instance.send(:stop_idle_activities)

      expect($stopped_scripts).to include('tome')
    end
  end

  # ---------------------------------------------------------------------------
  # give_and_take
  # ---------------------------------------------------------------------------

  describe '#give_and_take' do
    it 'returns nil when room_id is nil' do
      instance = build_instance
      expect(instance.send(:give_and_take, nil, ['gem'], ['sword'])).to be_nil
    end

    it 'returns nil when both give and take items are nil' do
      instance = build_instance
      expect(instance.send(:give_and_take, 123, nil, nil)).to be_nil
    end

    it 'handles nil give_items without crashing' do
      instance = build_instance
      DRRoom.room_objs = []
      expect { instance.send(:give_and_take, 123, nil, ['sword']) }.not_to raise_error
    end

    it 'handles nil take_items without crashing' do
      instance = build_instance
      expect { instance.send(:give_and_take, 123, ['gem'], nil) }.not_to raise_error
    end

    it 'handles empty array give_items without crashing' do
      instance = build_instance
      DRRoom.room_objs = []
      expect { instance.send(:give_and_take, 123, [], ['sword']) }.not_to raise_error
    end

    it 'handles empty array take_items without crashing' do
      instance = build_instance
      expect { instance.send(:give_and_take, 123, ['gem'], []) }.not_to raise_error
    end

    it 'walks to room even when both item lists are empty arrays' do
      instance = build_instance
      expect(DRCT).to receive(:walk_to).with(123)

      instance.send(:give_and_take, 123, [], [])
    end

    it 'only runs take when give_items is nil' do
      instance = build_instance
      DRRoom.room_objs = ['a sword']
      allow(DRC).to receive(:right_hand).and_return(nil)
      allow(DRC).to receive(:left_hand).and_return(nil)

      instance.send(:give_and_take, 123, nil, ['sword'])

      sent = drain_sent_messages
      expect(sent).to include('stow sword')
      expect(sent).not_to include(a_string_matching(/get my/))
    end
  end

  # ---------------------------------------------------------------------------
  # tip
  # ---------------------------------------------------------------------------

  describe '#tip' do
    it 'does not tip when wealth exactly equals threshold (boundary: > not >=)' do
      instance = build_instance
      allow(DRCM).to receive(:wealth).with('Crossing').and_return(100)
      allow(DRCM).to receive(:minimize_coins).and_return([50])

      instance.send(:tip, 100, 50, 'Healer', 'Crossing')

      sent = drain_sent_messages
      expect(sent).not_to include(a_string_matching(/give/))
    end

    it 'tips each denomination from minimize_coins' do
      instance = build_instance
      allow(DRCM).to receive(:wealth).with('Crossing').and_return(200)
      allow(DRCM).to receive(:minimize_coins).with(50).and_return([30, 20])

      instance.send(:tip, 100, 50, 'Healer', 'Crossing')

      sent = drain_sent_messages
      expect(sent).to include('give Healer 30')
      expect(sent).to include('give Healer 20')
    end

    it 'does not tip when tip_amount is nil' do
      instance = build_instance
      allow(DRCM).to receive(:wealth).with('Crossing').and_return(200)

      instance.send(:tip, 100, nil, 'Healer', 'Crossing')

      sent = drain_sent_messages
      expect(sent).not_to include(a_string_matching(/give/))
    end

    it 'does not tip when empath is nil' do
      instance = build_instance
      allow(DRCM).to receive(:wealth).with('Crossing').and_return(200)

      instance.send(:tip, 100, 50, nil, 'Crossing')

      sent = drain_sent_messages
      expect(sent).not_to include(a_string_matching(/give/))
    end
  end

  # ---------------------------------------------------------------------------
  # stow?
  # ---------------------------------------------------------------------------

  describe '#stow?' do
    it 'returns true without stowing when no room objects match' do
      instance = build_instance
      DRRoom.room_objs = ['a chair', 'a table']

      result = instance.send(:stow?, 'sword')

      expect(result).to be true
      expect(drain_sent_messages).to be_empty
    end

    it 'drops item and returns false when item is stuck in hand after stow' do
      instance = build_instance
      DRRoom.room_objs = ['a sword']
      allow(DRC).to receive(:right_hand).and_return('sword')
      allow(DRC).to receive(:left_hand).and_return(nil)

      result = instance.send(:stow?, 'sword')

      expect(result).to be false
      sent = drain_sent_messages
      expect(sent).to include('stow sword')
      expect(sent).to include('drop sword')
    end

    it 'matches substrings in room objects (documents regex footgun)' do
      instance = build_instance
      # 'ring' regex matches 'string' in 'a shimmering string of beads'
      DRRoom.room_objs = ['a shimmering string of beads']
      allow(DRC).to receive(:right_hand).and_return(nil)
      allow(DRC).to receive(:left_hand).and_return(nil)

      instance.send(:stow?, 'ring')

      sent = drain_sent_messages
      # BUG: /ring/ matches 'string', causing a false stow attempt
      expect(sent).to include('stow ring')
    end
  end

  # ---------------------------------------------------------------------------
  # take
  # ---------------------------------------------------------------------------

  describe '#take' do
    it 'stops processing remaining items when first stow? fails' do
      instance = build_instance
      DRRoom.room_objs = ['a sword', 'a shield']
      allow(DRC).to receive(:right_hand).and_return('sword')
      allow(DRC).to receive(:left_hand).and_return(nil)

      instance.send(:take, %w[sword shield])

      sent = drain_sent_messages
      # sword stow fails (stuck in hand) -> break, never tries shield
      expect(sent).to include('stow sword')
      expect(sent).not_to include('stow shield')
    end
  end

  # ---------------------------------------------------------------------------
  # give
  # ---------------------------------------------------------------------------

  describe '#give' do
    it 'handles empty items array without iterating' do
      instance = build_instance
      expect(DRC).not_to receive(:bput)

      instance.send(:give, [])
    end

    it 'breaks loop on unexpected bput response' do
      instance = build_instance
      allow(DRC).to receive(:bput).and_return('Something unexpected')

      instance.send(:give, ['gem'])

      sent = drain_sent_messages
      # Should not drop -- unknown response triggers else -> break
      expect(sent).not_to include(a_string_matching(/drop/))
    end
  end
end
