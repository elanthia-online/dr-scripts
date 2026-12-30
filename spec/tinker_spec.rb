# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('tinker.lic', 'Tinker')

RSpec.describe Tinker do
  let(:tools) { ['drawknife', 'clamps', 'shaper', 'carving knife', 'rasp'] }

  before do
    $test_settings = OpenStruct.new(
      hometown: 'Crossing', crafting_container: 'backpack', crafting_items_in_container: [],
      tinkering_tools: tools, workorders_materials: {}, crafting_training_spells: []
    )
    $test_data.crafting = { 'shaping' => { 'Crossing' => { 'tool-room' => 1, 'stain-number' => 2, 'glue-number' => 3 } } }
    $test_data.recipes = OpenStruct.new(crafting_recipes: [])

    # Tools and materials are already in hand, so swap_tool and check_hand pass.
    allow(DRCI).to receive(:in_hands?).and_return(true)
    allow(DRCI).to receive(:in_left_hand?).and_return(true)
    allow(DRCC).to receive(:get_crafting_item)
    # find_recipe2 returns the STUDY reply when the chapter lists the recipe,
    # and nil (lich-5 #2753) when it doesn't.
    allow(DRCC).to receive(:find_recipe2).and_return('Roundtime: 10 sec.')
  end

  # Run initialize on a bare instance, capturing the first command handed to
  # work instead of running the crafting loop.
  def start(args)
    $parsed_args = args
    tinker = Tinker.allocate
    allow(tinker).to receive(:echo) # tinker calls a bare echo, which Lich allows
    allow(tinker).to receive(:work) { |command| @command = command }
    tinker.send(:initialize)
    tinker
  end

  describe 'the instructions form' do
    before do
      allow(DRCC).to receive(:study_instructions).and_return(Struct.new(:studied?, :discarded?).new(true, false))
    end

    it 'studies the instructions, then starts on the lumber' do
      start(instructions: 'instructions', material: 'maple', noun: 'crossbow')

      expect(DRCC).to have_received(:study_instructions).with('crossbow instructions', 'backpack', [], nil, true)
      expect(DRCC).to have_received(:get_crafting_item).with('maple lumber', 'backpack', [], nil)
      expect(@command).to eq('scrape my lumber with my drawknife')
    end

    it 'does not look in a recipe book or take the chapter 8 clamp path' do
      start(instructions: 'instructions', material: 'maple', noun: 'crossbow')

      expect(DRCC).not_to have_received(:find_recipe2)
      expect(@command).not_to include('clamp')
    end
  end

  # The stubs above say every tool is already in hand. This models the hands
  # themselves: a get fills the first free hand (and fails if both are full),
  # a stow empties the hand holding that item, and SWAP exchanges the hands.
  describe 'the instructions form, starting from different hands' do
    def model_hands(right: nil, left: nil)
      hands = { right: right, left: left }
      holding = ->(side, item) { !hands[side].nil? && hands[side].include?(item.to_s) }
      allow(DRC).to receive(:right_hand) { hands[:right] }
      allow(DRC).to receive(:left_hand) { hands[:left] }
      allow(DRCI).to receive(:in_hands?) { |item| holding.call(:right, item) || holding.call(:left, item) }
      allow(DRCI).to receive(:in_left_hand?) { |item| holding.call(:left, item) }
      allow(DRCI).to receive(:in_right_hand?) { |item| holding.call(:right, item) }
      allow(DRCC).to receive(:get_crafting_item) do |item, *|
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
        side = %i[right left].find { |s| hands[s].nil? }
        raise "no free hand for #{item}: #{hands.inspect}" unless side

        hands[side] = nil
        Struct.new(:studied?, :discarded?).new(true, false)
      end
      allow(DRC).to receive(:bput) do |command, *|
        hands[:right], hands[:left] = hands[:left], hands[:right] if command == 'swap'
        'Roundtime'
      end
      hands
    end

    {
      'empty hands'                      => {},
      'the drawknife in your right hand' => { right: 'drawknife' },
      'the drawknife in your left hand'  => { left: 'drawknife' }
    }.each do |label, start_hands|
      it "ends with the drawknife and lumber in hand, starting with #{label}" do
        hands = model_hands(**start_hands)

        expect { start(instructions: 'instructions', material: 'maple', noun: 'crossbow') }.not_to raise_error

        expect(hands.values).to contain_exactly('drawknife', 'maple lumber')
        expect(hands[:left]).to eq('maple lumber')
        expect(@command).to eq('scrape my lumber with my drawknife')
      end
    end
  end

  # lich-5's DRCC.study_instructions does the get, the study and the stow;
  # these pin what tinker passes it and what tinker does with its answer.
  describe '#study_instructions' do
    # The fields of lich-5's DRCC::StudyInstructionsResult that tinker reads.
    let(:result_class) { Struct.new(:studied?, :discarded?) }
    # Instantiate without running initialize, setting only what the study reads.
    let(:tinker) do
      instance = Tinker.allocate
      { noun: 'crossbow', bag: 'backpack', bag_items: [], belt: nil, training_spells: [] }
        .each { |k, v| instance.instance_variable_set(:"@#{k}", v) }
      instance
    end

    before do
      allow(DRC).to receive(:message)
      allow(tinker).to receive(:magic_cleanup)
    end

    it 'studies with DRCC.study_instructions, passing the bag, its items and the belt, without letting DRCC stop the script' do
      expect(DRCC).to receive(:study_instructions).with('crossbow instructions', 'backpack', [], nil, true).and_return(result_class.new(true, false))
      expect(DRC).not_to receive(:bput)

      tinker.study_instructions

      expect(tinker).not_to have_received(:magic_cleanup)
    end

    it 'carries on after the study that used the last of the instructions' do
      allow(DRCC).to receive(:study_instructions).and_return(result_class.new(true, true))

      expect { tinker.study_instructions }.not_to raise_error
    end

    it 'stops, with magic cleanup, when the study did not complete' do
      allow(DRCC).to receive(:study_instructions).and_return(result_class.new(false, false))

      expect { tinker.study_instructions }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('***Could not study the crossbow instructions. Exiting.***')
      expect(tinker).to have_received(:magic_cleanup)
    end

    it 'sends no crafting command after a study that does not complete' do
      allow(DRCC).to receive(:study_instructions).and_return(result_class.new(false, false))
      allow(DRC).to receive(:message)

      expect { start(instructions: 'instructions', material: 'maple', noun: 'crossbow') }.to raise_error(SystemExit)
      expect(DRCC).not_to have_received(:get_crafting_item).with('drawknife', any_args)
      expect(DRCC).not_to have_received(:get_crafting_item).with('maple lumber', any_args)
      expect(@command).to be_nil
    end

    it 'keeps no local copy of the study loop' do
      expect(Tinker.constants.grep(/\ASTUDY_/)).to be_empty
      expect(Tinker.private_instance_methods + Tinker.instance_methods).not_to include(:stop_studying)
    end
  end

  describe 'crossbow enhancements' do
    it 'maps the enhancement name to its recipe' do
      tinker = start(recipe_name: 'lighten', noun: 'crossbow')

      expect(tinker.instance_variable_get(:@recipe_name)).to eq('crossbow lightening')
    end

    it 'still finds the recipe and starts with the clamps' do
      start(recipe_name: 'laminate', noun: 'crossbow')

      expect(DRCC).to have_received(:find_recipe2).with(8, 'crossbow lamination')
      expect(@command).to eq('push my crossbow with my clamp')
    end
  end
  # Since lich-5 #2753, find_recipe2 returns nil, without studying, when the
  # chapter doesn't list the recipe. Tinkering on would work a recipe that was
  # never studied, so the run stops: book put away, status 1 because nothing
  # was made, before any tool, material or crafting command.
  describe 'a recipe the chapter does not list' do
    let(:unlisted) { "tinker: 'light crossbow' isn't in chapter 3 of the book. Stopping before anything is made." }
    let(:book_args) { { chapter: '3', recipe_name: 'light crossbow', material: 'maple', noun: 'crossbow', skip: 'skip' } }

    before do
      allow(DRCC).to receive(:find_recipe2).and_return(nil)
      allow(DRCC).to receive(:stow_crafting_item)
      allow(DRCC).to receive(:check_consumables)
      allow(DRSkill).to receive(:getrank).and_return(100)
      allow(Lich::Messaging).to receive(:msg)
    end

    # Starts tinker with exit raising SystemExit with its status, and returns
    # the status, or nil when tinker went on to work.
    def stop_status(args, settings = {})
      settings.each { |key, value| $test_settings[key] = value }
      $parsed_args = args
      tinker = Tinker.allocate
      allow(tinker).to receive(:echo)
      allow(tinker).to receive(:work) { |command| @command = command }
      allow(tinker).to receive(:exit) { |status| raise SystemExit.new(status) }
      @tinker = tinker
      tinker.send(:initialize)
      nil
    rescue SystemExit => e
      e.status
    end

    context 'with the basic tinkering book' do
      it 'puts the book away, then stops with status 1 and says why' do
        order = []
        allow(DRCC).to receive(:stow_crafting_item).with('tinkering book', 'backpack', nil) { order << :book_stowed }
        allow(Lich::Messaging).to receive(:msg).with('bold', unlisted) { order << :said }

        expect(stop_status(book_args)).to eq(1)
        expect(order).to eq(%i[book_stowed said])
      end

      it 'fetches no tool or lumber and sends no crafting command' do
        expect(stop_status(book_args)).to eq(1)
        expect(DRCC).not_to have_received(:get_crafting_item).with('drawknife', any_args)
        expect(DRCC).not_to have_received(:get_crafting_item).with('maple lumber', any_args)
        expect(@command).to be_nil
      end

      it 'releases training magic before stopping' do
        allow(DRC).to receive(:bput).and_return('You release')

        expect(stop_status(book_args, crafting_training_spells: ['Symbiosis'])).to eq(1)
        expect(DRC).to have_received(:bput).with('release mana', any_args)
      end
    end

    context 'with a master crafting book' do
      it 'stops with status 1 and gets or stows no basic book' do
        expect(stop_status(book_args, master_crafting_book: 'master engineering book')).to eq(1)
        expect(DRCC).to have_received(:find_recipe2).with(3, 'light crossbow', 'master engineering book', 'tinkering')
        expect(DRCC).not_to have_received(:get_crafting_item).with('tinkering book', any_args)
        expect(DRCC).not_to have_received(:stow_crafting_item).with('tinkering book', any_args)
        expect(Lich::Messaging).to have_received(:msg).with('bold', unlisted)
      end
    end

    context 'for an enhancement' do
      it 'stops with status 1 before the clamps' do
        expect(stop_status({ recipe_name: 'laminate', noun: 'crossbow' })).to eq(1)
        expect(DRCC).not_to have_received(:get_crafting_item).with('clamps', any_args)
        expect(@command).to be_nil
      end
    end

    # An empty reply is a bput timeout on the study, not an unlisted recipe:
    # find_recipe2 says nothing about it, so tinker goes on as before.
    ['Roundtime: 10 sec.', ''].each do |reply|
      it "goes on to work after #{reply.inspect}" do
        allow(DRCC).to receive(:find_recipe2).and_return(reply)

        expect(stop_status(book_args)).to be_nil
        expect(@command).to eq('scrape my lumber with my drawknife')
        expect(Lich::Messaging).not_to have_received(:msg).with('bold', unlisted)
      end
    end
  end

  # The crafting loop reads two flags: 'tinker-done' ends the craft (stamp,
  # stow, exit) and 'tinkering-assembly' names the part to assemble. Lich tests
  # every raw server line against every Flags matcher (DRParser.check_events);
  # `deliver` does the same with the matchers tinker registered. The line
  # arrives with the reply to the first crafting step.
  describe 'lines heard while crafting' do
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

    # Runs the shaping loop on a crossbow for up to three commands, delivering
    # `line` with the first reply. Returns the commands sent and whether the
    # script exited.
    def craft_hearing(line)
      tinker = start(recipe_name: 'laminate', noun: 'crossbow')
      allow(tinker).to receive(:work).and_call_original
      allow(tinker).to receive(:exit) { throw :tinker_exited }
      sent = []
      allow(DRC).to receive(:bput) do |command, *|
        throw :tinker_stopped if sent.size >= 3
        sent << command
        deliver(line) if sent.size == 1
        'Roundtime'
      end
      exited = true
      catch(:tinker_exited) do
        catch(:tinker_stopped) { tinker.work('shape my crossbow with my shaper') }
        exited = false
      end
      { sent: sent, exited: exited }
    end

    def player_shapes(text)
      [
        %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
        %(<preset id='speech'>Mallory says</preset>, "#{text}"),
        %(<preset id='speech'>Mallory whispers</preset>, "#{text}")
      ]
    end

    describe 'the finished-item line' do
      [
        'Applying the final touches, you complete working on a crossbow.',
        '<pushBold/>Applying the final touches, you complete working on a crossbow.',
        'You finish the crossbow, which benefits from the successful lamination process.'
      ].each do |line|
        it "finishes the item on #{line.inspect}" do
          run = craft_hearing(line)

          expect(run[:exited]).to be(true)
          expect(run[:sent]).to eq(['shape my crossbow with my shaper', 'lift'])
        end
      end

      [
        'Applying the final touches, you complete working on a crossbow.',
        'You finish the crossbow, which benefits from the successful lamination process.'
      ].each do |text|
        it "keeps crafting when another player's speech or ESP carries #{text.inspect}" do
          player_shapes(text).each do |line|
            run = craft_hearing(line)

            expect(run[:exited]).to be(false), line
            expect(run[:sent]).to eq(['shape my crossbow with my shaper'] * 3), line
          end
        end
      end
    end

    # The game logs on hand have no assembly lines, so these carry each
    # pattern's own text at the start of a plain game line.
    describe 'the assembly lines' do
      {
        'The crossbow appears ready to be reinforced with some backer material.'                => 'assemble my crossbow with my backer',
        'You need another bone, wood or horn backing material to continue crafting a crossbow.' => 'assemble my crossbow with my backer',
        'You need another finished bow string to continue crafting a crossbow.'                 => 'assemble my crossbow with my string',
        'You need another finished long wooden pole to continue crafting a crossbow.'           => 'assemble my crossbow with my long pole',
        'You need another finished short leather cord to continue crafting a crossbow.'         => 'assemble my crossbow with my cord',
        'You need another lenses to continue crafting a crossbow.'                              => 'assemble my crossbow with my lenses',
        'You need another finished mechanism to continue crafting a crossbow.'                  => 'assemble my mechanism with my crossbow',
        'You must assemble the strips to continue crafting a crossbow.'                         => 'assemble my crossbow with my strips',
        'You need another barbed boltheads to continue crafting a crossbow.'                    => 'assemble my crossbow with my barbed boltheads',
        'You need another bolt flights to continue crafting a crossbow.'                        => 'assemble my crossbow with my bolt flights'
      }.each do |text, assemble|
        it "runs '#{assemble}' on #{text.inspect}" do
          run = craft_hearing(text)

          expect(run[:sent]).to eq(['shape my crossbow with my shaper', assemble, 'shape my crossbow with my shaper'])
        end

        it "assembles nothing when another player's speech or ESP carries #{text.inspect}" do
          player_shapes(text).each do |line|
            run = craft_hearing(line)

            expect(run[:sent]).to eq(['shape my crossbow with my shaper'] * 3), line
          end
        end
      end

      # Messages anchored to the line start still match when the game puts
      # tags in front of them.
      {
        '<pushBold/>You need another bone, wood or horn backing material to continue crafting a crossbow.' => 'assemble my crossbow with my backer',
        '<pushBold/>You must assemble the strips to continue crafting a crossbow.'                         => 'assemble my crossbow with my strips',
        '<pushBold/>You need another barbed boltheads to continue crafting a crossbow.'                    => 'assemble my crossbow with my barbed boltheads',
        '<pushBold/>You need another bolt flights to continue crafting a crossbow.'                        => 'assemble my crossbow with my bolt flights'
      }.each do |line, assemble|
        it "runs '#{assemble}' on #{line.inspect}" do
          run = craft_hearing(line)

          expect(run[:sent]).to eq(['shape my crossbow with my shaper', assemble, 'shape my crossbow with my shaper'])
        end
      end
    end
  end
end
