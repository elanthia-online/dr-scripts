# frozen_string_literal: true

require 'ostruct'
require 'yaml'

require_relative 'spec_helper'

load_lic_class('craft.lic', 'Craft')

RSpec.describe Craft do
  let(:craft) { described_class.allocate }
  let(:recipes) { YAML.load_file(File.expand_path('../data/base-recipes.yaml', __dir__), aliases: true)['crafting_recipes'] }
  let(:chest_unguent) { recipes.find { |recipe| recipe['name'] == 'some chest unguent' } }
  let(:blister_cream) { recipes.find { |recipe| recipe['name'] == 'some blister cream' } }
  # The hands remedy.lic leaves when it ends.
  let(:remedy_hands) { [nil, nil] }

  before do
    $left_hand = nil
    $right_hand = nil
    $test_data.crafting = { 'remedies' => { 'Crossing' => { 'catalyst' => 'coal nugget', 'stock-room' => 8774 } } }
    craft.instance_variable_set(:@hometown, 'Crossing')
    craft.instance_variable_set(:@bag, 'backpack')
    craft.instance_variable_set(:@belt, nil)
    craft.instance_variable_set(:@worn_trashcan, nil)
    craft.instance_variable_set(:@worn_trashcan_verb, nil)
    craft.instance_variable_set(:@training_room, 1234)
    craft.instance_variable_set(:@debug, nil)
    # Every herb is on hand and the catalyst is bought: brew goes straight to remedy.
    allow(craft).to receive(:check_alchemy_herbs).and_return({})
    allow(craft).to receive(:money_for_training?).and_return(true)
    allow(DRCC).to receive(:stow_crafting_item)
    allow(DRCT).to receive(:walk_to)
    allow(DRCI).to receive(:dispose_trash)
    allow(DRCI).to receive(:in_hands?) { |item| ReplayCommons.held?(item) }
    allow(DRC).to receive(:wait_for_script_to_complete) do |name, _args|
      $left_hand, $right_hand = remedy_hands if name == 'remedy'
    end
  end

  # 2026-12-17 player report: refreshment elixir, two dozen stacks of fresh
  # blue flowers in the pack, and craft foraging on every run. The check got
  # "blue flower" first, which by name reaches only the fresh flowers, and
  # counted that one small stack as the herb on hand. A fresh flower can't
  # go in a remedy, so only the prepared name is checked.
  describe '#check_alchemy_herbs' do
    let(:sent) { [] }

    # @param replies [Hash{String => String}] command => reply; any other
    #   get finds nothing
    def game_replies(replies)
      allow(DRC).to receive(:bput) do |command, *_patterns|
        sent << command
        replies.fetch(command) { command.start_with?('get ') ? 'What were you referring to?' : '' }
      end
    end

    before { allow(craft).to receive(:check_alchemy_herbs).and_call_original }

    # The inventory feed lists these stacks, each directly in an open
    # container (a duffel bag unless named).
    #
    # @param stacks [Hash{String => String}] id => full name
    # @param held [Hash{String => String}] id => full name, of stacks in a
    #   hand
    # @param noun [String] the container's noun
    # @return [void]
    def feed_lists(stacks, held = {}, noun = 'bag')
      bag = double("feed #{noun}", id: '77343474', noun: noun, container?: true, closed?: false, in_selector: nil)
      items = stacks.map { |id, long| double("feed item #{long}", id: id, long: long, name: long, relation: 'in', parent_item: bag, held?: false) }
      items += held.map { |id, long| double("held item #{long}", id: id, long: long, name: long, relation: 'righthand', parent_item: nil, held?: true) }
      allow(Lich::Common::Inventory).to receive(:refresh).and_return(double('feed snapshot', all: items))
    end

    context 'when the inventory feed lists the herbs' do
      before { $test_data[:ingredients] = OpenStruct.new(ingredients: YAML.unsafe_load_file(File.expand_path('../data/base-ingredients.yaml', __dir__))['ingredients']) }

      # 2026-12-18 Nelis log, 18:44: 25 dried red flowers bought from the
      # shop and stowed in the duffel bag; `get my dried flower` answered
      # "What were you referring to?", so craft bought more and skipped
      # Alchemy ("Missing alchemy ingredients: red flower").
      it 'counts the shop dried red flowers by id, never by name' do
        feed_lists('79829034' => 'some dried red flowers')
        game_replies('count #79829034' => 'You count out 25 pieces of material there.')

        expect(craft.check_alchemy_herbs('red flower' => 25)).to eq({})
        expect(sent).to eq(['count #79829034'])
      end

      it 'sums every stack of the prepared form and leaves the fresh ones out' do
        feed_lists('11' => 'some red flowers', '12' => 'some dried red flowers', '13' => 'some dried red flowers')
        game_replies('count #12' => 'You count out 10 pieces of material there.', 'count #13' => 'There is only one part left of the dried red flowers.')

        expect(craft.check_alchemy_herbs('red flower' => 25)).to eq('red flower' => 25)
        expect(sent).to eq(['count #12', 'count #13'])
      end

      it 'counts a herb named by the start of its name by its prepared full name (dioica: dried dioica)' do
        feed_lists('79829081' => 'some dried dioica')
        game_replies('count #79829081' => 'You count out 6 pieces of material there.')

        expect(craft.check_alchemy_herbs('dioica' => 5)).to eq({})
        expect(sent).to eq(['count #79829081'])
      end

      # Review on #8493: a held stack was left out, so the count came to 0
      # and craft bought 25 more. The old check by name counted it ("You are
      # already holding"); brew stows both hands before remedy starts.
      it 'counts a prepared stack held in a hand, and still leaves out a held fresh one' do
        feed_lists({ '12' => 'some dried red flowers' }, { '21' => 'some dried red flowers', '22' => 'some red flowers' })
        game_replies('count #12' => 'You count out 10 pieces of material there.', 'count #21' => 'You count out 15 pieces of material there.')

        expect(craft.check_alchemy_herbs('red flower' => 25)).to eq({})
        expect(sent).to eq(['count #12', 'count #21'])
      end

      it 'counts a one-part stack as one piece' do
        feed_lists('12' => 'some dried red flowers', '13' => 'a dried red flowers')
        game_replies('count #12' => 'You count out 24 pieces of material there.', 'count #13' => 'There is only one part left of the dried red flowers.')

        expect(craft.check_alchemy_herbs('red flower' => 25)).to eq({})
        expect(sent).to eq(['count #12', 'count #13'])
      end

      it 'counts a stack the game no longer finds by its id as none' do
        feed_lists('12' => 'some dried red flowers')
        game_replies('count #12' => 'I could not find what you were referring to.')

        expect(craft.check_alchemy_herbs('red flower' => 25)).to eq('red flower' => 25)
        expect(sent).to eq(['count #12'])
      end

      it 'counts no stack whose full name is only close to the prepared one' do
        feed_lists('12' => 'a dried red flower', '13' => 'some dried red flowers petals', '14' => 'some dried blue flowers')
        game_replies({})

        expect(craft.check_alchemy_herbs('red flower' => 25)).to eq('red flower' => 25)
        expect(sent).to eq([])
      end

      # A worn bucket lists what was dropped in until it is flushed; that
      # stack is on its way out, so it is no herb on hand.
      it 'counts no stack in a trash can' do
        feed_lists({ '12' => 'some dried red flowers' }, {}, 'bucket')
        game_replies({})

        expect(craft.check_alchemy_herbs('red flower' => 25)).to eq('red flower' => 25)
        expect(sent).to eq([])
      end

      it 'counts no stack that was thrown away' do
        feed_lists('12' => 'some dried red flowers', '13' => 'some dried red flowers')
        allow(DRCI).to receive(:thrown_away?) { |id| id == '12' }
        game_replies('count #13' => 'You count out 25 pieces of material there.')

        expect(craft.check_alchemy_herbs('red flower' => 25)).to eq({})
        expect(sent).to eq(['count #13'])
      end

      it 'counts by name, as before, when the feed gives no listing' do
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
        game_replies('get my dried flower' => 'You get', 'count my dried flower' => 'You count out 25 pieces of material there.')

        expect(craft.check_alchemy_herbs('red flower' => 25)).to eq({})
        expect(sent).to eq(['get my dried flower', 'count my dried flower'])
      end

      it 'asks the feed once per herb' do
        feed_lists('12' => 'some dried red flowers', '13' => 'some dried red flowers')
        game_replies('count #12' => 'You count out 25 pieces of material there.', 'count #13' => 'You count out 25 pieces of material there.')

        craft.check_alchemy_herbs('red flower' => 25)
        expect(Lich::Common::Inventory).to have_received(:refresh).once
      end
    end

    it 'counts the crushed blue flowers, never asking for the fresh ones' do
      game_replies('get my blue flower' => 'You get', 'get my crushed flower' => 'You get',
                   'count my crushed flower' => 'You count out 30 pieces of material there.')

      expect(craft.check_alchemy_herbs('blue flower' => 25)).to eq({})
      expect(sent).to eq(['get my crushed flower', 'count my crushed flower'])
      expect(DRCC).to have_received(:stow_crafting_item).with('crushed flower', 'backpack', nil)
    end

    it 'is short of blue flowers with only fresh ones on hand' do
      game_replies('get my blue flower' => 'You get', 'count my blue flower' => 'You count out 30 pieces of material there.')

      expect(craft.check_alchemy_herbs('blue flower' => 25)).to eq('blue flower' => 25)
      expect(sent).to eq(['get my crushed flower'])
    end

    it 'checks red flowers by their dried name' do
      game_replies('get my dried flower' => 'You get', 'count my dried flower' => 'You count out 10 pieces of material there.')

      expect(craft.check_alchemy_herbs('red flower' => 25)).to eq('red flower' => 25)
      expect(sent).to eq(['get my dried flower', 'count my dried flower'])
    end

    it 'checks any other herb by its own name' do
      game_replies('get my belradi' => 'You get', 'count my belradi' => 'You count out 5 pieces of material there.')

      expect(craft.check_alchemy_herbs('belradi' => 5)).to eq({})
      expect(sent).to eq(['get my belradi', 'count my belradi'])
    end
  end

  # remedy.lic gives no exit status; the product it leaves in hand is its
  # success signal.
  describe '#brew after remedy' do
    context 'when remedy leaves the product in hand' do
      # The product of 25:52559, "You get some plovik unguent from inside a
      # diamondique large mortar ...".
      let(:remedy_hands) { ['plovik unguent', nil] }

      # A guard that fires here would exit; not_to raise_error turns that
      # into a failure instead of a silent end of the whole run.
      it 'runs remedy with the arguments of today and throws the product away' do
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error

        expect(DRC).to have_received(:wait_for_script_to_complete)
          .with('remedy', ['remedies', 3, 'some chest unguent', 'plovik', 'na', 'coal nugget', 'mortar', 'unguent'])
        expect(DRCI).to have_received(:dispose_trash).with('unguent', nil, nil)
        expect(displayed_messages).not_to include(a_string_matching(/did not leave/))
      end

      # 2026-12-18 Nelis log: craft threw the vigor poultices away by name,
      # `put my poultices in my bucket`.
      it 'throws the product away by the id the hand shows' do
        allow(DRC).to receive(:wait_for_script_to_complete) do |name, _args|
          next unless name == 'remedy'

          $left_hand, $right_hand = remedy_hands
          $hand_item_ids = { left: ['plovik unguent', '80105472'] }
        end
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(DRCI).to have_received(:dispose_trash).with('#80105472', nil, nil)
      end

      it 'looks for the catalyst in one feed listing, with no TAP' do
        bag = double('feed duffel bag', id: '77343474', noun: 'bag', container?: true, closed?: false, in_selector: nil, worn?: true, held?: false)
        nugget = double('feed nugget', id: '79862047', long: 'a massive coal nugget', name: 'a massive coal nugget', noun: 'nugget',
                                       relation: 'in', parent_item: bag, held?: false)
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(double('feed snapshot', all: [nugget]))
        allow(DRCI).to receive(:exists?)
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(DRCI).not_to have_received(:exists?).with('coal nugget')
        expect(craft).not_to have_received(:money_for_training?)
      end

      # The 2026-12-20 reported log's shape, for the nugget: an item in a
      # container inside a worn container is out of reach of `get my coal
      # nugget` (the holy water, in a silver vial in the worn backpack, was
      # out of reach of `get my water`). craft then makes sure of the coins
      # for one, as when none is carried.
      it 'counts no catalyst in a box inside the worn bag, and makes sure of the coins for one' do
        bag = double('feed duffel bag', id: '77343474', noun: 'bag', container?: true, closed?: false, in_selector: nil, worn?: true, held?: false)
        box = double('feed box', id: '77343475', noun: 'box', container?: true, closed?: false, in_selector: nil, worn?: false, held?: false,
                                 relation: 'in', parent_item: bag)
        nugget = double('feed nugget', id: '79862047', long: 'a massive coal nugget', name: 'a massive coal nugget', noun: 'nugget',
                                       relation: 'in', parent_item: box, held?: false)
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(double('feed snapshot', all: [nugget]))
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(craft).to have_received(:money_for_training?).with(4000, 'Alchemy')
      end

      it 'counts a catalyst in a container held in hand as not carried' do
        pouch = double('feed pouch', id: '77343476', noun: 'pouch', container?: true, closed?: false, in_selector: nil, worn?: false, held?: true)
        nugget = double('feed nugget', id: '79862047', long: 'a massive coal nugget', name: 'a massive coal nugget', noun: 'nugget',
                                       relation: 'in', parent_item: pouch, held?: false)
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(double('feed snapshot', all: [nugget]))
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(craft).to have_received(:money_for_training?).with(4000, 'Alchemy')
      end

      it 'counts a catalyst held in hand as carried' do
        nugget = double('held nugget', id: '79862047', long: 'a massive coal nugget', name: 'a massive coal nugget', noun: 'nugget',
                                       relation: 'lefthand', parent_item: nil, held?: true)
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(double('feed snapshot', all: [nugget]))
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(craft).not_to have_received(:money_for_training?)
      end

      it 'counts no catalyst in a worn trash can' do
        bucket = double('feed bucket', id: '77343477', noun: 'bucket', container?: true, closed?: false, in_selector: nil, worn?: true, held?: false)
        nugget = double('feed nugget', id: '79862047', long: 'a massive coal nugget', name: 'a massive coal nugget', noun: 'nugget',
                                       relation: 'in', parent_item: bucket, held?: false)
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(double('feed snapshot', all: [nugget]))
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(craft).to have_received(:money_for_training?).with(4000, 'Alchemy')
      end

      it 'counts no catalyst that was thrown away' do
        bag = double('feed duffel bag', id: '77343474', noun: 'bag', container?: true, closed?: false, in_selector: nil, worn?: true, held?: false)
        nugget = double('feed nugget', id: '79862047', long: 'a massive coal nugget', name: 'a massive coal nugget', noun: 'nugget',
                                       relation: 'in', parent_item: bag, held?: false)
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(double('feed snapshot', all: [nugget]))
        allow(DRCI).to receive(:thrown_away?).with('79862047').and_return(true)
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(craft).to have_received(:money_for_training?).with(4000, 'Alchemy')
      end

      it 'counts no other nugget as the catalyst' do
        bag = double('feed duffel bag', id: '77343474', noun: 'bag', container?: true, closed?: false, in_selector: nil, worn?: true, held?: false)
        nugget = double('feed nugget', id: '79862048', long: 'a massive iron nugget', name: 'a massive iron nugget', noun: 'nugget',
                                       relation: 'in', parent_item: bag, held?: false)
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(double('feed snapshot', all: [nugget]))
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(craft).to have_received(:money_for_training?).with(4000, 'Alchemy')
      end

      it 'taps for the catalyst, as before, when the feed gives no listing' do
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
        allow(DRCI).to receive(:exists?).with('coal nugget').and_return(true)
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(DRCI).to have_received(:exists?).with('coal nugget')
        expect(craft).not_to have_received(:money_for_training?)
      end

      it 'finds it in the right hand too' do
        remedy_hands.reverse!
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.not_to raise_error
        expect(DRCI).to have_received(:dispose_trash).with('unguent', nil, nil)
      end
    end

    context 'when remedy leaves no product in hand' do
      it 'stops without disposing, so dispose_trash cannot get a stored remedy of that noun and throw it away' do
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.to raise_error(SystemExit)

        expect(displayed_messages).to include('Craft: remedy did not leave some chest unguent (unguent) in hand. Stopping.')
        expect(DRCI).not_to have_received(:dispose_trash)
      end

      it 'stops when remedy leaves only its vessel and stirrer in hand' do
        remedy_hands.replace(['diamondique mortar', 'pestle'])
        expect { craft.brew(blister_cream, 2000) }.to raise_error(SystemExit)

        expect(DRC).to have_received(:wait_for_script_to_complete)
          .with('remedy', ['remedies', 2, 'some blister cream', 'red flower', 'nemoih', 'coal nugget', 'mortar', 'cream'])
        expect(displayed_messages).to include('Craft: remedy did not leave some blister cream (cream) in hand. Stopping.')
        expect(DRCI).not_to have_received(:dispose_trash)
      end

      it 'stops when another remedy kind is in hand' do
        remedy_hands.replace(['belradi elixir', nil])
        expect { craft.brew(chest_unguent, 4000, herb2: 'na') }.to raise_error(SystemExit)
        expect(DRCI).not_to have_received(:dispose_trash)
      end
    end

    it 'still returns before remedy when the recipe is missing' do
      craft.brew(nil, 4000)
      expect(DRC).not_to have_received(:wait_for_script_to_complete)
    end
  end
end
