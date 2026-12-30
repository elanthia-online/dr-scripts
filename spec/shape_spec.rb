# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('shape.lic', 'Shape')

RSpec.describe Shape do
  # Instantiate without running initialize, setting only what prep reads.
  let(:shape) do
    instance = Shape.allocate
    {
      instruction: 'instructions', noun: 'bow', material: 'maple', chapter: 6,
      bag: 'backpack', bag_items: [], belt: nil,
      settings: OpenStruct.new(crafting_training_spells: [])
    }.each { |k, v| instance.instance_variable_set(:"@#{k}", v) }
    instance
  end

  # Models the hands: a get fills the first free hand (and does nothing if the
  # item is already held, or if both hands are full), a stow empties the hand
  # holding that item, and SWAP exchanges the hands.
  def model_hands(right: nil, left: nil)
    hands = { right: right, left: left }
    holding = ->(side, item) { !hands[side].nil? && hands[side].include?(item.to_s) }
    allow(DRC).to receive(:right_hand) { hands[:right] }
    allow(DRC).to receive(:left_hand) { hands[:left] }
    allow(DRC).to receive(:right_hand_noun) { hands[:right]&.split&.last }
    allow(DRCI).to receive(:in_left_hand?) { |item| holding.call(:left, item) }
    allow(DRCI).to receive(:in_right_hand?) { |item| holding.call(:right, item) }
    allow(DRCC).to receive(:get_crafting_item) do |item, *|
      next if holding.call(:right, item) || holding.call(:left, item)

      side = %i[right left].find { |s| hands[s].nil? }
      hands[side] = item if side
    end
    allow(DRCC).to receive(:stow_crafting_item) do |item, *|
      side = %i[right left].find { |s| item && holding.call(s, item) }
      hands[side] = nil if side
      true
    end
    # DRCC.study_instructions gets the instructions and puts them away again.
    allow(DRCC).to receive(:study_instructions) do |item, *|
      raise "no free hand for #{item}: #{hands.inspect}" unless hands.values.any?(&:nil?)

      Struct.new(:studied?, :discarded?).new(true, false)
    end
    allow(DRC).to receive(:bput) do |command, *|
      hands[:right], hands[:left] = hands[:left], hands[:right] if command == 'swap'
      'Roundtime'
    end
    hands
  end

  describe '#prep with instructions' do
    {
      'empty hands'                      => {},
      'the drawknife in your right hand' => { right: 'drawknife' },
      'the drawknife in your left hand'  => { left: 'drawknife' }
    }.each do |label, start_hands|
      it "ends with the drawknife and lumber in hand, starting with #{label}" do
        hands = model_hands(**start_hands)

        command = nil
        expect { command = shape.prep }.not_to raise_error

        expect(hands.values).to contain_exactly('drawknife', 'maple lumber')
        expect(hands[:left]).to eq('maple lumber')
        expect(command).to eq('scrape my lumber with my drawknife')
      end
    end
  end

  # Since lich-5 #2753, find_recipe2 returns nil, without studying, when
  # the chapter doesn't list the recipe; it returns the STUDY reply when it
  # does. Shaping on would work a recipe that was never studied, so the run
  # stops: the book put away, status 1 because nothing was made, before any
  # tool or lumber is taken out.
  describe '#prep from the book' do
    let(:unlisted) { "shape: 'a toy bow' isn't in chapter 2 of the book. Stopping before anything is made." }

    before do
      shape.instance_variable_set(:@instruction, nil)
      shape.instance_variable_set(:@chapter, 2)
      shape.instance_variable_set(:@recipe_name, 'a toy bow')
      allow(DRCA).to receive(:crafting_magic_routine)
      allow(DRSkill).to receive(:getrank).and_return(100)
      allow(Lich::Messaging).to receive(:msg)
    end

    def stop_status
      shape.prep
      nil
    rescue SystemExit => e
      e.status
    end

    context 'with the basic shaping book' do
      it 'puts the book away, then stops with status 1 and says why' do
        hands = model_hands
        allow(DRCC).to receive(:find_recipe2).with(2, 'a toy bow').and_return(nil)
        order = []
        allow(Lich::Messaging).to receive(:msg).with('bold', unlisted) { order << [:said, hands.dup] }

        expect(stop_status).to eq(1)
        expect(order).to eq([[:said, { right: nil, left: nil }]])
        expect(DRCC).to have_received(:get_crafting_item).with('shaping book', 'backpack', [], nil)
        expect(DRCC).to have_received(:stow_crafting_item).with('shaping book', 'backpack', nil)
      end

      it 'takes out no tool or lumber and sends no craft command' do
        model_hands
        allow(DRCC).to receive(:find_recipe2).and_return(nil)
        expect(DRCC).not_to receive(:get_crafting_item).with('drawknife', any_args)
        expect(DRCC).not_to receive(:get_crafting_item).with('maple lumber', any_args)
        expect(DRC).not_to receive(:bput).with(/\Ascrape |\Ashape |\Apush /, any_args)

        expect(stop_status).to eq(1)
      end

      it 'releases training magic before stopping' do
        model_hands
        allow(DRCC).to receive(:find_recipe2).and_return(nil)
        expect(shape).to receive(:magic_cleanup)

        expect(stop_status).to eq(1)
      end

      # An empty reply is a bput timeout on the study, not an unlisted
      # recipe: find_recipe2 says nothing about it, so shape goes on as before.
      ['Roundtime: 10 sec.', ''].each do |reply|
        it "goes on to the drawknife and lumber after #{reply.inspect}" do
          hands = model_hands
          allow(DRCC).to receive(:find_recipe2).with(2, 'a toy bow').and_return(reply)
          expect(Lich::Messaging).not_to receive(:msg).with('bold', unlisted)

          command = nil
          expect { command = shape.prep }.not_to raise_error
          expect(command).to eq('scrape my lumber with my drawknife')
          expect(hands.values).to contain_exactly('drawknife', 'maple lumber')
        end
      end
    end

    context 'with a master crafting book' do
      before do
        shape.instance_variable_set(:@settings, OpenStruct.new(crafting_training_spells: [], master_crafting_book: 'master shaping book'))
      end

      it 'stops with status 1 and gets or stows no basic book' do
        model_hands
        allow(DRCC).to receive(:find_recipe2).with(2, 'a toy bow', 'master shaping book', 'shaping').and_return(nil)
        expect(DRCC).not_to receive(:get_crafting_item).with('shaping book', any_args)
        expect(DRCC).not_to receive(:stow_crafting_item).with('shaping book', any_args)
        expect(Lich::Messaging).to receive(:msg).with('bold', unlisted)

        expect(stop_status).to eq(1)
      end

      it 'goes on when the study reply comes back' do
        model_hands
        allow(DRCC).to receive(:find_recipe2).with(2, 'a toy bow', 'master shaping book', 'shaping').and_return('Roundtime: 10 sec.')

        expect(shape.prep).to eq('scrape my lumber with my drawknife')
      end
    end
  end

  # lich-5's DRCC.study_instructions does the get, the study and the stow;
  # these pin what shape passes it and what shape does with its answer.
  describe '#study_instructions' do
    # The fields of lich-5's DRCC::StudyInstructionsResult that shape reads.
    let(:result_class) { Struct.new(:studied?, :discarded?) }

    before do
      allow(DRC).to receive(:message)
      allow(shape).to receive(:magic_cleanup)
    end

    it 'studies with DRCC.study_instructions, passing the bag, its items and the belt, without letting DRCC stop the script' do
      expect(DRCC).to receive(:study_instructions).with('bow instructions', 'backpack', [], nil, true).and_return(result_class.new(true, false))
      expect(DRC).not_to receive(:bput)

      shape.study_instructions

      expect(shape).not_to have_received(:magic_cleanup)
    end

    it 'carries on after the study that used the last of the instructions' do
      allow(DRCC).to receive(:study_instructions).and_return(result_class.new(true, true))

      expect { shape.study_instructions }.not_to raise_error
    end

    it 'stops, with magic cleanup, when the study did not complete' do
      allow(DRCC).to receive(:study_instructions).and_return(result_class.new(false, false))

      expect { shape.study_instructions }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('***Could not study the bow instructions. Exiting.***')
      expect(shape).to have_received(:magic_cleanup)
    end

    it 'sends no crafting command after a study that does not complete' do
      model_hands
      allow(DRCC).to receive(:study_instructions).and_return(result_class.new(false, false))
      allow(DRCA).to receive(:crafting_magic_routine)

      expect { shape.prep }.to raise_error(SystemExit)
      expect(DRCC).not_to have_received(:get_crafting_item).with('drawknife', any_args)
      expect(DRCC).not_to have_received(:get_crafting_item).with('maple lumber', any_args)
    end

    it 'keeps no local copy of the study loop' do
      expect(Shape.constants.grep(/\ASTUDY_/)).to be_empty
      expect(Shape.private_instance_methods + Shape.instance_methods).not_to include(:stop_studying)
    end
  end

  describe 'crafting message flags' do
    # Runs the real initialize, which registers the Flags, without starting
    # the craft.
    let(:crafter) do
      $test_settings = OpenStruct.new(hometown: 'Crossing', crafting_training_spells: [])
      $test_data = OpenStruct.new(crafting: { 'shaping' => { 'Crossing' => {} } })
      $parsed_args = OpenStruct.new(finish: 'trash', recipe_name: +'longbow', material: 'maple', noun: 'bow')
      instance = Shape.allocate
      allow(instance).to receive(:prep).and_return('shape my bow with my shaper')
      allow(instance).to receive(:work)
      instance.send(:initialize)
      instance
    end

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

    # Other players' text, in the raw forms the Flags see.
    def player_lines(text)
      [
        %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
        %([General][Mallory] "#{text}"),
        %(<preset id='speech'>Mallory says</preset>, "#{text}"),
        %(Mallory says, "#{text}"),
        %(Mallory whispers, "#{text}")
      ]
    end

    # Runs the craft loop with every step answering Roundtime; `line` arrives
    # with the first step's output. Returns the commands sent and :exited
    # (finish ran) or :carried_on (a second craft step was sent).
    def run_craft(line)
      sent = []
      allow(DRC).to receive(:bput) do |command, *|
        sent << command
        # Not StopIteration: Kernel#loop would swallow it.
        raise 'craft carried on' if sent.count { |c| c.start_with?('shape my') } > 1

        deliver(line) if sent.size == 1
        'Roundtime'
      end
      allow(DRC).to receive(:right_hand).and_return('shaper')
      allow(DRC).to receive(:right_hand_noun).and_return('shaper')
      allow(DRCI).to receive(:dispose_trash)
      allow(crafter).to receive(:work).and_call_original
      outcome = begin
        crafter.work('shape my bow with my shaper')
      rescue SystemExit
        :exited
      rescue RuntimeError => e
        raise unless e.message == 'craft carried on'

        :carried_on
      end
      [sent, outcome]
    end

    describe "'shaping-done'" do
      real_done = [
        'Applying the final touches, you complete working on a maple longbow.',
        'The longbow shows signs of a new strength from the successful lamination process.'
      ]

      real_done.each do |line|
        it "finishes the craft on the game's line: #{line}" do
          sent, outcome = run_craft(line)

          expect(outcome).to eq(:exited)
          expect(DRCI).to have_received(:dispose_trash).with('bow', nil, nil)
          expect(sent).to eq(['shape my bow with my shaper', 'stow feet'])
        end
      end

      ['Applying the final touches, you complete working on a maple longbow.',
       'from the successful cable-backing process'].each do |text|
        it "keeps crafting, and does not trash the item, when another player sends: #{text}" do
          player_lines(text).each do |line|
            Flags.reset('shaping-done')
            sent, outcome = run_craft(line)

            expect(Flags['shaping-done']).to be(false), line
            expect(outcome).to eq(:carried_on), line
            expect(sent).to eq(['shape my bow with my shaper'] * 2), line
          end
          expect(DRCI).not_to have_received(:dispose_trash)
        end
      end
    end

    describe "'shaping-assembly'" do
      # The part each game line asks for, as assemble_part gets and assembles it.
      real_parts = {
        'The longbow appears ready to be reinforced with some backer.'                                => 'backer',
        'The longbow appears ready to be strengthened with some leather strips.'                      => 'strips',
        'Glue should now be applied to the longbow and assembly with the backing material can begin.' => 'backer',
        'You need another bone, wood or horn backing material to continue crafting.'                  => 'backer',
        'You need another finished bow string to continue crafting.'                                  => 'string',
        'You need another finished long wooden pole to continue crafting.'                            => 'long pole',
        'You need another finished short wooden pole to continue crafting.'                           => 'short pole',
        'You need another finished leather strips to continue crafting.'                              => 'leather strips',
        'You need another finished short leather cord to continue crafting.'                          => 'short cord',
        'You must assemble the backer before you can continue.'                                       => 'backer',
        'You must assemble the strips before you can continue.'                                       => 'strips',
        'You need another arrow flights to continue crafting.'                                        => 'arrow flights',
        'You need another bronze arrowheads to continue crafting.'                                    => 'bronze arrowheads'
      }

      def assembly_commands
        commands = []
        allow(DRC).to receive(:right_hand).and_return('shaper')
        allow(DRC).to receive(:right_hand_noun).and_return('shaper')
        allow(DRCC).to receive(:get_crafting_item)
        allow(DRCC).to receive(:stow_crafting_item)
        allow(DRC).to receive(:bput) { |command, *| commands << command && 'affix it securely in place' }
        crafter.assemble_part
        commands
      end

      real_parts.each do |line, part|
        # Tables take four legs (base-recipes: four long or short poles), and
        # the game asks for the first one only.
        times = part.end_with?(' pole') ? 4 : 1

        it "assembles the #{part} #{times}x on the game's line: #{line}" do
          crafter
          deliver(line)

          expect(assembly_commands).to eq(["assemble my bow with my #{part}"] * times)
          expect(DRCC).to have_received(:get_crafting_item).with(part, nil, nil, nil).exactly(times).times
        end
      end

      real_parts.each_key do |text|
        it "does not assemble when another player sends: #{text}" do
          crafter
          player_lines(text).each do |line|
            deliver(line)

            expect(Flags['shaping-assembly']).to be(false), line
          end
          expect(assembly_commands).to be_empty
          expect(DRCC).not_to have_received(:get_crafting_item)
        end
      end
    end
  end
end
