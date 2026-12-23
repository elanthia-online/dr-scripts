# frozen_string_literal: true

require 'yaml'
require_relative 'spec_helper'

# Load the MakeSteel class (the trailing MakeSteel.new is not executed;
# load_lic_class extracts only the class body).
load_lic_class('makesteel.lic', 'MakeSteel')

RSpec.describe MakeSteel do
  # Build a bare instance and inject the ivars the methods under test read,
  # rather than driving the full #initialize workflow.
  def build(hometown: 'Shard', use_private_forge: false, private_forge: nil, settings: OpenStruct.new)
    instance = MakeSteel.allocate
    instance.instance_variable_set(:@hometown, hometown)
    instance.instance_variable_set(:@use_private_forge, use_private_forge)
    instance.instance_variable_set(:@private_forge, private_forge)
    instance.instance_variable_set(:@settings, settings)
    instance
  end

  before do
    $test_data[:crafting] = {
      'blacksmithing' => {
        'Shard'      => { 'private_forge' => 51_058 },
        'Crossing'   => { 'private_forge' => 16_936 },
        'Riverhaven' => {} # no private forge
      }
    }
  end

  describe '#validate_private_forge' do
    it 'does nothing when use_private_forge is disabled' do
      instance = build(hometown: 'Riverhaven', use_private_forge: false, private_forge: nil)
      expect { instance.validate_private_forge }.not_to raise_error
    end

    it 'does nothing when the hometown has a private forge' do
      instance = build(hometown: 'Shard', use_private_forge: true, private_forge: 51_058)
      expect { instance.validate_private_forge }.not_to raise_error
    end

    it 'exits when enabled but the hometown has no private forge' do
      instance = build(hometown: 'Riverhaven', use_private_forge: true, private_forge: nil)
      expect { instance.validate_private_forge }.to raise_error(SystemExit)
    end

    it 'lists only blacksmithing towns that have a private forge' do
      allow(Lich::Messaging).to receive(:msg)
      instance = build(hometown: 'Riverhaven', use_private_forge: true, private_forge: nil)
      expect { instance.validate_private_forge }.to raise_error(SystemExit)
      expect(Lich::Messaging).to have_received(:msg)
        .with('bold', /Towns with private forges: (Shard, Crossing|Crossing, Shard)/)
    end
  end

  describe '#find_crucible' do
    it 'navigates to the private forge, then finds a crucible, when enabled' do
      instance = build(hometown: 'Shard', use_private_forge: true, private_forge: 51_058)
      expect(DRCC).to receive(:go_to_private_forge).with('Shard', instance.instance_variable_get(:@settings)).ordered
      expect(DRCC).to receive(:find_empty_crucible).with('Shard').ordered
      instance.find_crucible
    end

    it 'still looks for a crucible when the private forge cannot be reached' do
      instance = build(hometown: 'Shard', use_private_forge: true, private_forge: 51_058)
      allow(DRCC).to receive(:go_to_private_forge).and_return(false)
      expect(DRCC).to receive(:find_empty_crucible).with('Shard')
      instance.find_crucible
    end

    it 'does not navigate to a private forge when disabled' do
      instance = build(hometown: 'Riverhaven', use_private_forge: false, private_forge: nil)
      expect(DRCC).not_to receive(:go_to_private_forge)
      expect(DRCC).to receive(:find_empty_crucible).with('Riverhaven')
      instance.find_crucible
    end
  end

  # 2026-12-22 player log: a 21-ingot run bought 84 nuggets and put 63
  # coal and 21 iron in the crucible, every step unchecked. With the coal
  # gone, `put my nugget in crucible` would take the next nugget, iron.
  describe 'checking each step' do
    let(:instance) { build }

    before do
      instance.instance_variable_set(:@stock_room, 8775)
      allow(Lich::Messaging).to receive(:msg)
      allow(DRCI).to receive(:stow_hands)
    end

    describe '#order_stow' do
      let(:bag) { OpenStruct.new(name: 'heavy silk duffel bag', noun: 'bag', id: '102971544') }

      before do
        instance.instance_variable_set(:@settings, OpenStruct.new(crafting_container: 'duffel bag'))
        $worn_items = [bag]
      end

      # 2026-12-22 player log: each nugget went `stow my nugget`, into the
      # traveler's pack, not the crafting container.
      it 'buys the nugget and puts it in the crafting container by the id the hand shows, keeping the id' do
        allow(DRCT).to receive(:order_item_result).with(8775, 2) do
          $right_hand = 'massive coal nugget'
          $hand_ids = { 'massive coal nugget' => '103230001' }
          :bought
        end
        expect(DRCI).to receive(:put_away_item?).with('#103230001', '#102971544').and_return(true)
        expect(DRCI).not_to receive(:stow_item?)
        instance.order_stow(2)
        expect(instance.nugget_ids('coal nugget')).to eq(['103230001'])
        expect(instance.nugget_ids('iron nugget')).to eq([])
      end

      it 'stows by name, as before, when the hand shows no id' do
        allow(DRCT).to receive(:order_item_result) { $right_hand = 'massive iron nugget' and :bought }
        expect(DRCI).to receive(:stow_item?).with('nugget').and_return(true)
        instance.order_stow(7)
        expect(instance.nugget_ids('iron nugget')).to eq([])
      end

      { no_coins: 'not enough coin on hand', hands_full: 'both hands are full', unreachable: "couldn't reach the shop", timeout: 'no reply', nil => 'no reply' }.each do |result, why|
        it "stops, stowing nothing, when the purchase answers #{result.inspect}" do
          allow(DRCT).to receive(:order_item_result).and_return(result)
          expect(DRCI).not_to receive(:put_away_item?)
          expect(DRCI).not_to receive(:stow_item?)
          expect(Lich::Messaging).to receive(:msg).with('bold', "makesteel: Could not buy a iron nugget (#{why}).")
          expect { instance.order_stow(7) }.to raise_error(SystemExit)
        end
      end

      # Review on #8537: a crafting container that fills partway through
      # 84 nuggets stopped the run with the coin spent; `stow my nugget`
      # used to carry on.
      context 'when the crafting container refuses a nugget' do
        def buying(*ids)
          queue = ids.dup
          allow(DRCT).to receive(:order_item_result) do
            id = queue.shift
            $right_hand = 'massive coal nugget'
            $hand_ids = { 'massive coal nugget' => id }
            :bought
          end
        end

        it 'stows it by id instead, keeps the id, and says so once' do
          buying('5')
          expect(DRCI).to receive(:put_away_item?).with('#5', '#102971544').and_return(false)
          expect(DRCI).to receive(:stow_item?).with('#5').and_return(true)
          expect(Lich::Messaging).to receive(:msg).with('plain', "makesteel: Your duffel bag didn't take the coal nugget; stowing it and the rest instead.")
          instance.order_stow(2)
          expect(instance.nugget_ids('coal nugget')).to eq(['5'])
        end

        it 'stows every later nugget straight away, without trying the container again' do
          buying('5', '6', '7')
          expect(DRCI).to receive(:put_away_item?).once.and_return(false)
          expect(DRCI).to receive(:stow_item?).with('#5').ordered.and_return(true)
          expect(DRCI).to receive(:stow_item?).with('#6').ordered.and_return(true)
          expect(DRCI).to receive(:stow_item?).with('#7').ordered.and_return(true)
          3.times { instance.order_stow(2) }
          expect(Lich::Messaging).to have_received(:msg).once
          expect(instance.nugget_ids('coal nugget')).to eq(%w[5 6 7])
        end

        it 'stops when the stow fails too' do
          buying('5')
          allow(DRCI).to receive(:put_away_item?).and_return(false)
          allow(DRCI).to receive(:stow_item?).with('#5').and_return(false)
          expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: Could not put the coal nugget (#5) in your duffel bag or stow it.')
          expect { instance.order_stow(2) }.to raise_error(SystemExit)
          expect(instance.nugget_ids('coal nugget')).to eq([])
        end
      end

      it 'puts it away by id with no crafting container set, leaving the container to DRCI' do
        instance.instance_variable_set(:@settings, OpenStruct.new(crafting_container: nil))
        allow(DRCT).to receive(:order_item_result) { $right_hand = 'massive coal nugget' and $hand_ids = { 'massive coal nugget' => '6' } and :bought }
        expect(DRCI).to receive(:put_away_item?).with('#6', nil).and_return(true)
        instance.order_stow(2)
      end
    end

    describe '#add_nugget' do
      it 'gets the nugget and puts it in the crucible' do
        expect(DRCI).to receive(:get_item?).with('coal nugget').and_return(true)
        expect(DRC).to receive(:bput).with('put my nugget in crucible', any_args).and_return('You put your nugget in the granite crucible.')
        instance.add_nugget('coal nugget', 0, 63)
      end

      it 'stops, putting nothing in, when there is no coal left to get' do
        allow(DRCI).to receive(:get_item?).with('coal nugget').and_return(false)
        expect(DRC).not_to receive(:bput)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: No coal nugget left to get after 40 of 63; the crucible holds what went in so far.')
        expect { instance.add_nugget('coal nugget', 40, 63) }.to raise_error(SystemExit)
      end

      it 'stops when the crucible already holds too much metal' do
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRC).to receive(:bput).and_return('You decide that smelting such a volume of metal at once would be dangerous')
        expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: Too much metal in the crucible to smelt at once.')
        expect { instance.add_nugget('iron nugget', 3, 21) }.to raise_error(SystemExit)
      end

      it 'stops when the put gets no reply it knows' do
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRC).to receive(:bput).and_return('')
        expect(Lich::Messaging).to receive(:msg).with('bold', "makesteel: The iron nugget didn't go in the crucible (3 of 21 in).")
        expect { instance.add_nugget('iron nugget', 3, 21) }.to raise_error(SystemExit)
      end
    end

    describe '#smelt_ingot' do
      it 'buys and adds three coal and one iron per ingot for high carbon' do
        allow(instance).to receive(:find_crucible)
        allow(DRC).to receive(:wait_for_script_to_complete)
        allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
        allow(DRCI).to receive(:stow_item?).and_return(true)
        bought = []
        allow(DRCT).to receive(:order_item_result) { |_room, num| bought << num && :bought }
        added = []
        allow(instance).to receive(:add_nugget) { |name, *| added << name }

        instance.smelt_ingot(2, 'h')

        expect(bought.tally).to eq(7 => 2, 2 => 6)
        expect(added.tally).to eq('coal nugget' => 6, 'iron nugget' => 2)
        expect(added.first(6)).to all(eq('coal nugget'))
      end

      # smelt exits early (no rod or shovel) with the nuggets in the
      # crucible; a refine would then clear the crucible and refine an
      # older ingot.
      context 'after smelt' do
        before do
          allow(instance).to receive(:find_crucible)
          allow(instance).to receive(:add_nugget)
          allow(DRCT).to receive(:order_item_result).and_return(:bought)
          allow(DRCI).to receive(:stow_item?).with('nugget').and_return(true)
        end

        it 'stops, before putting anything away, when smelt left no ingot in hand' do
          allow(DRC).to receive(:wait_for_script_to_complete)
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(false)
          expect(DRCI).not_to receive(:stow_item?).with('ingot')
          expect(Lich::Messaging).to receive(:msg).with('bold', "makesteel: smelt didn't leave a steel ingot in hand, so it stopped early; the metal is still in the crucible.")
          expect { instance.smelt_ingot(1, 'l') }.to raise_error(SystemExit)
        end

        it 'stows the ingot smelt left in hand' do
          allow(DRC).to receive(:wait_for_script_to_complete)
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
          expect(DRCI).to receive(:stow_item?).with('ingot').and_return(true)
          expect(Lich::Messaging).not_to receive(:msg).with('bold', anything)
          instance.smelt_ingot(1, 'l')
        end

        it 'says so when the ingot cannot be put away, and goes on' do
          allow(DRC).to receive(:wait_for_script_to_complete)
          allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
          allow(DRCI).to receive(:stow_item?).with('ingot').and_return(false)
          expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: Could not put away the steel ingot; it is still in your hands.')
          expect { instance.smelt_ingot(1, 'l') }.not_to raise_error
        end
      end
    end

    describe '#refine' do
      before do
        $test_data[:crafting]['blacksmithing']['Shard']['finisher-room'] = 8775
        allow(instance).to receive(:find_crucible)
        allow(DRCI).to receive(:exists?).with('flux').and_return(true)
      end

      # Review on #8536, round 2: a refine's smelt that stopped early (a
      # missing tool or flux) left the metal in the crucible, and the
      # failed stow then said the ingot was in hand.
      it "says the metal is still in the crucible when the refine's smelt leaves no ingot in hand" do
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRC).to receive(:bput).and_return('You put your ingot in the granite crucible.')
        allow(DRC).to receive(:wait_for_script_to_complete)
        allow(DRCI).to receive(:in_hands?).with('ingot').and_return(false)
        expect(DRCI).not_to receive(:stow_item?).with('ingot')
        expect(Lich::Messaging).to receive(:msg).with('bold', "makesteel: smelt didn't leave a steel ingot in hand, so it stopped early; the metal is still in the crucible.")
        expect { instance.refine }.to raise_error(SystemExit)
      end

      it 'stows the refined ingot smelt left in hand' do
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRC).to receive(:bput).and_return('You put your ingot in the granite crucible.')
        allow(DRC).to receive(:wait_for_script_to_complete)
        allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
        expect(DRCI).to receive(:stow_item?).with('ingot').and_return(true)
        instance.refine
      end

      it 'stops when the steel ingot cannot be got' do
        allow(DRCI).to receive(:get_item?).with('steel ingot').and_return(false)
        expect(DRC).not_to receive(:bput)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: Could not get the steel ingot to refine.')
        expect { instance.refine }.to raise_error(SystemExit)
      end

      it 'stops when the flux cannot be bought, saying why' do
        allow(DRCI).to receive(:exists?).with('flux').and_return(false)
        allow(DRCT).to receive(:order_item_result).and_return(:no_coins)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: Could not buy flux for the refine (not enough coin on hand).')
        expect { instance.refine }.to raise_error(SystemExit)
      end

      it "stops when the ingot doesn't go in the crucible, before smelting" do
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRC).to receive(:bput).and_return('')
        expect(DRC).not_to receive(:wait_for_script_to_complete)
        expect { instance.refine }.to raise_error(SystemExit)
      end
    end
  end

  # 2026-12-22 player log: every nugget went `get my coal nugget` and `put
  # my nugget in crucible`; the ingot `stow my ingot`, then `get my steel
  # ingot` and `put my steel ingot in crucible` for the refine.
  describe 'the crucible work by id' do
    let(:instance) { build(settings: OpenStruct.new(crafting_container: 'duffel bag', forging_belt: nil)) }

    before do
      $worn_items = [OpenStruct.new(name: 'heavy silk duffel bag', noun: 'bag', id: '102971544')]
      $room_loot = [OpenStruct.new(name: 'granite crucible', noun: 'crucible', id: '103206470')]
      allow(Lich::Messaging).to receive(:msg)
      allow(DRCI).to receive(:stow_hands)
    end

    it 'gets the nugget by the id kept at purchase and puts it in the crucible by id' do
      instance.nugget_ids('coal nugget') << '103230001'
      expect(DRCI).to receive(:get_item?).with('#103230001') do
        $right_hand = 'massive coal nugget'
        $hand_ids = { 'massive coal nugget' => '103230001' }
        true
      end
      expect(DRC).to receive(:bput).with('put #103230001 in #103206470', any_args).and_return('You put your nugget in the granite crucible.')
      instance.add_nugget('coal nugget', 0, 3)
      expect(instance.nugget_ids('coal nugget')).to be_empty
    end

    it 'gets by name when the game cannot find the id, and still puts by the id the hand shows' do
      instance.nugget_ids('iron nugget') << '9'
      allow(DRCI).to receive(:get_item?).with('#9').and_return(false)
      expect(DRCI).to receive(:get_item?).with('iron nugget') do
        $right_hand = 'massive iron nugget'
        $hand_ids = { 'massive iron nugget' => '10' }
        true
      end
      expect(DRC).to receive(:bput).with('put #10 in #103206470', any_args).and_return('You put your nugget in the granite crucible.')
      instance.add_nugget('iron nugget', 0, 1)
    end

    it 'puts by name in the crucible by noun when neither shows an id' do
      $room_loot = []
      allow(DRCI).to receive(:get_item?).and_return(true)
      expect(DRC).to receive(:bput).with('put my nugget in crucible', any_args).and_return('You put your nugget in the granite crucible.')
      instance.add_nugget('coal nugget', 0, 1)
    end

    it 'names the crucible by noun when the room shows two' do
      $room_loot << OpenStruct.new(name: 'iron crucible', noun: 'crucible', id: '1')
      expect(instance.crucible_ref).to eq('crucible')
    end

    it 'puts the smelted ingot in the crafting container by id and refines it by that id' do
      $right_hand = 'steel ingot'
      $hand_ids = { 'steel ingot' => '103260000' }
      expect(DRCI).to receive(:put_away_item?).with('#103260000', '#102971544').and_return(true)
      instance.put_away_steel_ingot

      $right_hand = nil
      allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
      allow(instance).to receive(:find_crucible)
      allow(DRCI).to receive(:exists?).with('flux').and_return(true)
      expect(DRCI).to receive(:get_item?).with('#103260000') { $right_hand = 'steel ingot' }
      expect(DRC).to receive(:bput).with('put #103260000 in #103206470', any_args).and_return('You put your ingot in the granite crucible.')
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRCI).to receive(:put_away_item?)
      instance.refine
    end

    # Review on #8538: a refused put left the ingot in hand with no word;
    # `stow my ingot` used the stow container.
    it 'gets a stowed ingot back for the refine by its id, wherever it is, never by name' do
      instance.instance_variable_set(:@ingot_id, '103260000')
      allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
      allow(instance).to receive(:find_crucible)
      allow(DRCI).to receive(:exists?).with('flux').and_return(true)
      expect(DRCI).to receive(:get_item?).with('#103260000') { $right_hand = 'steel ingot' }
      expect(DRCI).not_to receive(:get_item?).with('steel ingot')
      allow(DRC).to receive(:bput).and_return('You put your ingot in the granite crucible.')
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      instance.refine
    end

    it 'stows the ingot by id when the crafting container refuses it' do
      $right_hand = 'steel ingot'
      $hand_ids = { 'steel ingot' => '103260000' }
      allow(DRCI).to receive(:put_away_item?).with('#103260000', '#102971544').and_return(false)
      expect(DRCI).to receive(:stow_item?).with('#103260000').and_return(true)
      expect(Lich::Messaging).not_to receive(:msg)
      instance.put_away_steel_ingot
      expect(instance.instance_variable_get(:@ingot_id)).to eq('103260000')
    end

    it 'says so when neither the put nor the stow takes the ingot' do
      $right_hand = 'steel ingot'
      $hand_ids = { 'steel ingot' => '103260000' }
      allow(DRCI).to receive(:put_away_item?).and_return(false)
      allow(DRCI).to receive(:stow_item?).with('#103260000').and_return(false)
      expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: Could not put away the steel ingot; it is still in your hands.')
      instance.put_away_steel_ingot
    end

    it 'stows the ingot by name, as before, when the hand shows no id' do
      $right_hand = 'steel ingot'
      expect(DRCI).to receive(:stow_item?).with('ingot')
      instance.put_away_steel_ingot
    end

    it 'puts the flux it buys away through DRCC, by id, for smelt to find' do
      $test_data[:crafting]['blacksmithing']['Shard']['finisher-room'] = 8775
      allow(DRCT).to receive(:order_item_result) { $right_hand = 'flask of flux' and $hand_ids = { 'flask of flux' => '103258849' } and :bought }
      expect(DRCC).to receive(:stow_crafting_item).with('#103258849', 'duffel bag', nil)
      instance.buy_flux
    end
  end

  # 2026-12-22 player log: started in the Crossing private forge, makesteel
  # banked and bought in Shard (the hometown) and walked off to smelt there.
  describe "'here'" do
    let(:instance) { build(hometown: 'Crossing', settings: OpenStruct.new(hometown: 'Shard')) }

    before do
      allow(Lich::Messaging).to receive(:msg)
      allow(DRCI).to receive(:stow_hands)
      instance.instance_variable_set(:@here, 'here')
      instance.instance_variable_set(:@start_room, 52_507)
    end

    # 2026-12-22 player log: `;makesteel 21 refine here` in the Crossing
    # private forge banked in Shard: lich-5's ArgParser gave "here" to
    # 'type', whose option "h" matches it as a prefix.
    describe 'ARG_DEFINITIONS, through the ArgParser model' do
      def parsed(line)
        $parse_args_model = true
        $script_vars = [line, *line.split]
        parse_args(MakeSteel::ARG_DEFINITIONS)
      end

      it "sets here, and leaves the carbon at its default, for '21 refine here'" do
        args = parsed('21 refine here')
        expect(args.here).to eq('here')
        expect(args.type).to be_nil
        expect(args.refine).to eq('refine')
      end

      it "sets both for '21 h refine here' and '21 here m'" do
        expect(parsed('21 h refine here').to_h.slice(:here, :type)).to eq(here: 'here', type: 'h')
        expect(parsed('21 here m').to_h.slice(:here, :type)).to eq(here: 'here', type: 'm')
      end

      it "leaves here unset for the callers' forms: '5 refine' (newbie-gear) and '5 m'" do
        expect(parsed('5 refine').here).to be_nil
        expect(parsed('5 m').to_h.slice(:here, :type)).to eq(type: 'm')
      end
    end

    describe '#current_crafting_town' do
      {
        '[Crossing Forging Society, A Private Forge]' => 'Crossing',
        '[The Crossing, Trothfang Street]'            => 'Crossing',
        '[Shard Forging Society, Supply Stand]'       => 'Shard',
        '[Segoltha River, Midstream]'                 => nil,
        ''                                            => nil
      }.each do |title, town|
        it "is #{town.inspect} in #{title.inspect}" do
          XMLData.room_title = title
          expect(instance.current_crafting_town).to eq(town)
        end
      end

      it 'does not take a town named only after the comma' do
        XMLData.room_title = '[Riverbank Trail, near the Crossing]'
        expect(instance.current_crafting_town).to be_nil
      end

      # Review on #8539: Ratha's, the Volcano's and Shadow's Reach's titles
      # name no town, so the room id decides, from the real base-crafting
      # tables (forge.lic's and smith.lic's rule).
      context 'when the title names no town' do
        before do
          $test_data[:crafting] = YAML.unsafe_load_file(File.expand_path('../data/base-crafting.yaml', __dir__))
        end

        {
          [52_505, '']                                 => 'Volcano',
          [52_506, '']                                 => "Shadow's Reach",
          [19_252, '[Lava Forge, Forge]']              => 'Volcano',
          [16_406, '[Reach Forge, Eastern Smithy]']    => "Shadow's Reach",
          [10_762, '[Forging Society, Grinding Room]'] => 'Ratha'
        }.each do |(room, title), town|
          it "is #{town} in room #{room} #{title.inspect}" do
            XMLData.room_title = title
            allow(Room).to receive(:current).and_return(OpenStruct.new(id: room))
            expect(instance.current_crafting_town).to eq(town)
          end
        end

        it 'still takes the town the title names over the room id' do
          XMLData.room_title = '[Crossing Forging Society, A Private Forge]'
          allow(Room).to receive(:current).and_return(OpenStruct.new(id: 52_505))
          expect(instance.current_crafting_town).to eq('Crossing')
        end

        it 'gives the first town in the data when two list the same rooms (Leth Deriel copies Crossing)' do
          XMLData.room_title = '[Somewhere]'
          allow(Room).to receive(:current).and_return(OpenStruct.new(id: 16_936))
          expect(instance.current_crafting_town).to eq('Crossing')
        end

        it 'is nil for an unknown room' do
          XMLData.room_title = '[Segoltha River, Midstream]'
          allow(Room).to receive(:current).and_return(nil)
          expect(instance.current_crafting_town).to be_nil
        end
      end
    end

    describe '#town_here' do
      it 'is the town the room names' do
        XMLData.room_title = '[Crossing Forging Society, A Private Forge]'
        expect(instance.town_here).to eq('Crossing')
      end

      it 'falls back to the crafting hometown, saying so, when the room names none' do
        XMLData.room_title = '[Segoltha River, Midstream]'
        expect(DRCC).to receive(:crafting_hometown).and_return('Shard')
        expect(Lich::Messaging).to receive(:msg).with('bold', "makesteel: Can't tell which town this room is in; shopping in Shard.")
        expect(instance.town_here).to eq('Shard')
      end
    end

    describe '#find_crucible' do
      it 'walks back to the room it started in and smelts there, never to a hometown crucible' do
        allow(DRCC).to receive(:private_forge_room).with('Crossing').and_return(16_936)
        expect(DRCT).to receive(:walk_to).with(52_507).and_return(true)
        expect(DRCC).not_to receive(:find_empty_crucible)
        expect(DRCC).not_to receive(:go_to_private_forge)
        instance.find_crucible
      end

      it "goes back into the town's private forge through DRCC when it started there" do
        allow(DRCC).to receive(:private_forge_room).with('Crossing').and_return(52_507)
        expect(DRCC).to receive(:go_to_private_forge).with('Crossing', instance.instance_variable_get(:@settings)).and_return(true)
        expect(DRCT).not_to receive(:walk_to)
        instance.find_crucible
      end

      it 'stops when it cannot get back' do
        allow(DRCC).to receive(:private_forge_room).and_return(nil)
        allow(DRCT).to receive(:walk_to).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: Could not get back to room 52507 to smelt there.')
        expect { instance.find_crucible }.to raise_error(SystemExit)
      end

      it 'stops when the room has no empty crucible' do
        allow(DRCC).to receive(:private_forge_room).and_return(nil)
        allow(DRCT).to receive(:walk_to).and_return(true)
        allow(DRCC).to receive(:empty_crucible?).and_return(false)
        expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: There is no empty crucible here to smelt in.')
        expect { instance.find_crucible }.to raise_error(SystemExit)
      end

      # Review on #8539: from inside the rented forge, go_to_private_forge
      # made sure of 50,000 coin first and could leave for the bank.
      it 'does not walk at all when already in the room it started in, even the private forge' do
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 52_507))
        allow(DRCC).to receive(:private_forge_room).with('Crossing').and_return(52_507)
        expect(DRCC).not_to receive(:go_to_private_forge)
        expect(DRCT).not_to receive(:walk_to)
        expect(DRCC).to receive(:empty_crucible?).and_return(true)
        instance.find_crucible
      end

      # Review on #8539: DRCC.empty_crucible? tilts out molten metal and
      # trashes the rest, so it must not run on a crucible someone else
      # may have started on while makesteel was shopping.
      context 'with someone else in the room' do
        before do
          allow(DRCC).to receive(:private_forge_room).and_return(nil)
          allow(DRCT).to receive(:walk_to).and_return(true)
          DRRoom.pcs = ['Saelia']
        end

        it 'only looks, and stops, leaving a crucible that holds anything alone' do
          expect(DRCC).not_to receive(:empty_crucible?)
          allow(DRC).to receive(:bput).with('look in cruc', any_args).and_return('In the granite crucible you see some molten steel.')
          expect(Lich::Messaging).to receive(:msg).with('bold', "makesteel: Someone else is here and the crucible isn't empty, so makesteel leaves it alone.")
          expect { instance.find_crucible }.to raise_error(SystemExit)
        end

        it 'smelts in an empty crucible all the same' do
          expect(DRCC).not_to receive(:empty_crucible?)
          allow(DRC).to receive(:bput).with('look in cruc', any_args).and_return('There is nothing in there.')
          expect { instance.find_crucible }.not_to raise_error
        end

        it 'clears it as before when the only others are in the group' do
          DRRoom.group_members = ['Saelia']
          expect(DRCC).to receive(:empty_crucible?).and_return(true)
          instance.find_crucible
        end
      end
    end

    # Review on #8539: an unmapped room, or one with no crucible, was only
    # found out after every nugget was bought.
    describe 'checking the room before buying' do
      def run(line)
        $parse_args_model = true
        $script_vars = [line, *line.split]
        $test_settings = OpenStruct.new(crafting_container: 'duffel bag', hometown: 'Shard')
        XMLData.room_title = '[Crossing Forging Society, A Private Forge]'
        $test_data[:crafting]['blacksmithing']['Crossing']['stock-room'] = 8775
        MakeSteel.new
      end

      before do
        expect(DRCM).not_to receive(:ensure_copper_on_hand)
        expect(DRCT).not_to receive(:order_item_result)
      end

      it 'stops, with nothing bought, in a room the map does not know' do
        allow(Room).to receive(:current).and_return(nil)
        expect(DRC).not_to receive(:bput).with('tap crucible', any_args)
        expect(Lich::Messaging).to receive(:msg).with('bold', "makesteel: Can't tell which room this is, so makesteel couldn't walk back to it after shopping. Run it with 'here' in a mapped room.")
        expect { run('2 here') }.to raise_error(SystemExit)
      end

      it 'stops, with nothing bought, in a room with no crucible' do
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 52_507))
        allow(DRC).to receive(:bput).with('tap crucible', any_args).and_return('I could not find what you were referring to.')
        expect(Lich::Messaging).to receive(:msg).with('bold', 'makesteel: There is no crucible here to smelt in.')
        expect { run('2 here') }.to raise_error(SystemExit)
      end
    end
  end

  # The massive nuggets already in the crafting container go in first, and
  # only the rest are bought: every iron one, and the coal ones makesteel
  # bought itself (remedy and taskmaster keep a coal nugget as catalyst).
  describe 'using the nuggets already carried' do
    let(:instance) { build(settings: OpenStruct.new(crafting_container: 'duffel bag', forging_belt: nil)) }
    let(:bag_node) { double('duffel bag', closed?: false) }
    let(:snapshot) { double('snapshot').tap { |snap| allow(snap).to receive(:[]).with('102971544').and_return(bag_node) } }

    before do
      $worn_items = [OpenStruct.new(name: 'heavy silk duffel bag', noun: 'bag', id: '102971544')]
      instance.instance_variable_set(:@stock_room, 8775)
      instance.instance_variable_set(:@copper_needed, 42_000)
      allow(Lich::Messaging).to receive(:msg)
      allow(Lich::Common::Inventory).to receive(:refresh).and_return(snapshot)
      allow(instance).to receive(:find_crucible)
      allow(instance).to receive(:add_nugget)
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRCI).to receive(:in_hands?).with('ingot').and_return(true)
      allow(instance).to receive(:put_away_steel_ingot)
    end

    # +own+: how many massive coal nuggets makesteel remembers leaving in
    # the container (all of +coal+ unless given).
    def carrying(iron:, coal:, own: coal.size)
      allow(DRCI).to receive(:stored_ids).with('massive iron nugget', '102971544', snapshot: snapshot).and_return(iron)
      allow(DRCI).to receive(:stored_ids).with('massive coal nugget', '102971544', snapshot: snapshot).and_return(coal)
      UserVars.makesteel_coal_left = own
    end

    # Review on #8544: remedy.lic buys and uses a massive coal nugget as its
    # catalyst, and taskmaster keeps one for Nezhiri's tasks.
    context 'with coal makesteel did not buy' do
      it 'takes only as many as it left there, says how many it leaves alone, and buys the rest' do
        carrying(iron: %w[i1], coal: %w[c1 c2 c3], own: 2)
        bought = []
        allow(DRCT).to receive(:order_item_result) { |_room, num| bought << num && :bought }
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
        instance.smelt_ingot(1, 'h')
        expect(instance.nugget_ids('coal nugget').first(2)).to eq(%w[c1 c2])
        expect(instance.nugget_ids('coal nugget')).not_to include('c3')
        expect(bought.tally).to eq(2 => 1)
        expect(Lich::Messaging).to have_received(:msg).with('plain', "makesteel: Leaving 1 massive coal nugget in your duffel bag that makesteel didn't buy (remedy and taskmaster use one as a catalyst).")
      end

      it 'says so for a lone catalyst, with nothing else to take' do
        carrying(iron: [], coal: %w[catalyst], own: 0)
        allow(DRCT).to receive(:order_item_result).and_return(:bought)
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
        instance.use_carried_nuggets
        expect(instance.nugget_ids('coal nugget')).to be_empty
        expect(Lich::Messaging).to have_received(:msg).with('plain', "makesteel: Leaving 1 massive coal nugget in your duffel bag that makesteel didn't buy (remedy and taskmaster use one as a catalyst).")
      end

      # Review on #8544, round 2: item ids change at each login, so a
      # record of ids missed all 63 nuggets on a retry after a relog.
      it 'takes them all after a relog, when every id has changed' do
        UserVars.makesteel_coal_left = 63
        carrying(iron: Array.new(21) { |i| "new-i#{i}" }, coal: Array.new(63) { |i| "new-c#{i}" }, own: 63)
        expect(DRCT).not_to receive(:order_item_result)
        instance.smelt_ingot(21, 'h')
        expect(Lich::Messaging).to have_received(:msg).with('plain', 'makesteel: Using 63 massive coal nuggets from your duffel bag; buying 0.')
        expect(Lich::Messaging).not_to have_received(:msg).with('plain', /Leaving/)
      end

      it 'counts down to what the container holds, forgetting coal used or moved elsewhere' do
        carrying(iron: [], coal: %w[c2], own: 3)
        instance.use_carried_nuggets
        expect(UserVars.makesteel_coal_left).to eq(1)
      end

      it 'counts the coal it buys, and counts each one down once it is in the crucible' do
        UserVars.makesteel_coal_left = 1
        allow(DRCT).to receive(:order_item_result) do
          $right_hand = 'massive coal nugget'
          $hand_ids = { 'massive coal nugget' => '103230001' }
          :bought
        end
        allow(DRCI).to receive(:put_away_item?).and_return(true)
        instance.order_stow(2)
        expect(UserVars.makesteel_coal_left).to eq(2)

        allow(instance).to receive(:add_nugget).and_call_original
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRC).to receive(:bput).and_return('You put your nugget in the granite crucible.')
        instance.add_nugget('coal nugget', 0, 2)
        instance.add_nugget('coal nugget', 1, 2)
        instance.add_nugget('coal nugget', 2, 2)
        expect(UserVars.makesteel_coal_left).to eq(0)
      end

      it 'leaves the count alone for iron' do
        UserVars.makesteel_coal_left = 4
        allow(instance).to receive(:add_nugget).and_call_original
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(DRC).to receive(:bput).and_return('You put your nugget in the granite crucible.')
        instance.add_nugget('iron nugget', 0, 1)
        expect(UserVars.makesteel_coal_left).to eq(4)
      end
    end

    # Review on #8544: the feed lists a closed container's contents, but a
    # get can't reach them, and with nothing to buy no put opens it.
    context 'when the crafting container is closed' do
      let(:bag_node) { double('duffel bag', closed?: true) }

      it 'opens it before taking from it' do
        carrying(iron: %w[i1], coal: %w[c1])
        expect(DRCI).to receive(:open_container?).with('#102971544').and_return(true)
        expect(DRCT).not_to receive(:order_item_result)
        instance.smelt_ingot(1, 'l')
        expect(instance.nugget_ids('iron nugget')).to eq(%w[i1])
      end

      it 'buys every nugget, saying why, when it will not open' do
        carrying(iron: %w[i1], coal: %w[c1])
        allow(DRCI).to receive(:open_container?).and_return(false)
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
        expect(DRCT).to receive(:order_item_result).exactly(2).times.and_return(:bought)
        instance.smelt_ingot(1, 'l')
        expect(Lich::Messaging).to have_received(:msg).with('plain', "makesteel: Couldn't open your duffel bag; buying every nugget.")
      end

      it 'leaves it shut when it holds none of the nuggets' do
        carrying(iron: [], coal: [])
        expect(DRCI).not_to receive(:open_container?)
        allow(DRCT).to receive(:order_item_result).and_return(:bought)
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
        instance.smelt_ingot(1, 'l')
      end
    end

    it 'does not open a crafting container that is already open' do
      carrying(iron: %w[i1], coal: %w[c1])
      expect(DRCI).not_to receive(:open_container?)
      instance.smelt_ingot(1, 'l')
    end

    it 'buys nothing, and draws no coin, when the crafting container holds them all' do
      carrying(iron: Array.new(21) { |i| "i#{i}" }, coal: Array.new(63) { |i| "c#{i}" })
      expect(DRCT).not_to receive(:order_item_result)
      expect(DRCM).not_to receive(:ensure_copper_on_hand)
      instance.smelt_ingot(21, 'h')
      expect(Lich::Messaging).to have_received(:msg).with('plain', 'makesteel: Using 63 massive coal nuggets from your duffel bag; buying 0.')
    end

    it 'buys only the shortfall, drawing coin once, and puts the carried ones in first' do
      carrying(iron: %w[i1 i2], coal: %w[c1 c2 c3 c4])
      bought = []
      allow(DRCT).to receive(:order_item_result) { |_room, num| bought << num && :bought }
      expect(DRCM).to receive(:ensure_copper_on_hand).once.with(42_000, anything, anything).and_return(true)
      instance.smelt_ingot(3, 'h')
      expect(bought.tally).to eq(7 => 1, 2 => 5)
      expect(instance.nugget_ids('coal nugget').first(4)).to eq(%w[c1 c2 c3 c4])
    end

    it 'leaves any beyond what this run needs in the container' do
      carrying(iron: %w[i1 i2 i3], coal: %w[c1 c2 c3 c4 c5])
      expect(DRCT).not_to receive(:order_item_result)
      added = []
      allow(instance).to receive(:add_nugget) { |name, *| added << name }
      instance.smelt_ingot(1, 'h')
      expect(added.tally).to eq('coal nugget' => 3, 'iron nugget' => 1)
    end

    it 'asks for massive nuggets only, the size the ratio counts' do
      carrying(iron: [], coal: [])
      allow(DRCT).to receive(:order_item_result).and_return(:bought)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      instance.smelt_ingot(1, 'l')
      expect(DRCI).to have_received(:stored_ids).with('massive iron nugget', '102971544', snapshot: snapshot)
      expect(DRCI).to have_received(:stored_ids).with('massive coal nugget', '102971544', snapshot: snapshot)
    end

    it 'buys every nugget, saying why, when the feed does not answer' do
      allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
      allow(DRCT).to receive(:order_item_result).and_return(:bought)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      expect(DRCT).to receive(:order_item_result).exactly(2).times
      instance.smelt_ingot(1, 'l')
      expect(Lich::Messaging).to have_received(:msg).with('plain', "makesteel: Couldn't read what your duffel bag holds; buying every nugget.")
    end

    it 'buys every nugget when the crafting container is not one worn item it can name by id' do
      $worn_items = []
      expect(Lich::Common::Inventory).not_to receive(:refresh)
      allow(DRCT).to receive(:order_item_result).and_return(:bought)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      expect(DRCT).to receive(:order_item_result).exactly(2).times
      instance.smelt_ingot(1, 'l')
    end

    it 'draws coin for the flux only when it has to buy flux, once per run' do
      expect(DRCM).to receive(:ensure_copper_on_hand).once.and_return(true)
      $test_data[:crafting]['blacksmithing']['Shard']['finisher-room'] = 8775
      allow(DRCT).to receive(:order_item_result).and_return(:bought)
      allow(DRCC).to receive(:stow_crafting_item)
      instance.buy_flux
      instance.buy_flux
    end
  end
end
