# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('smelt-deeds.lic', 'SmeltDeeds')

# smelt-deeds.lic: the pure parts (arguments, a deed's material, which feed
# deeds are smelted, reply classification) and the crucible, tap and packet
# handling with the game faked.
RSpec.describe SmeltDeeds do
  # Minimal inventory feed item.
  item = Struct.new(:id, :noun, :name, :adjective, :relation, :parent_id, keyword_init: true)
  # Minimal GameObj (hand or room object).
  obj = Struct.new(:id, :noun, :name, keyword_init: true)

  describe '.read_args' do
    it 'reads the material, from=, to= and dry in any order' do
      expect(SmeltDeeds.read_args(%w[to=456 Damite from=#123 dry]))
        .to include(material: 'damite', from: '123', to: '456', dry: true)
    end

    it 'leaves the material nil when only options are given' do
      expect(SmeltDeeds.read_args(%w[from=123])[:material]).to be_nil
      expect(SmeltDeeds.read_args([])).to include(material: nil, from: nil, to: nil, dry: false)
    end

    it 'reports a from= or to= that is not an id, and any other name=value' do
      expect(SmeltDeeds.read_args(%w[damite from=rucksack])).to include(from: nil, error: 'Could not read from=rucksack')
      expect(SmeltDeeds.read_args(%w[damite from=123x])[:error]).to eq('Could not read from=123x')
      expect(SmeltDeeds.read_args(%w[damite to=bag size=5])[:error]).to eq('Could not read to=bag size=5')
      expect(SmeltDeeds.read_args(%w[damite from=#12 to=34])[:error]).to be_nil
    end

    it 'joins the words left over into the material' do
      expect(SmeltDeeds.read_args(%w[Yellow gold dry])).to include(material: 'yellow gold', dry: true, error: nil)
    end

    it 'reads the settings name to load' do
      expect(SmeltDeeds.read_args(%w[krakenite settings=task from=5])).to include(material: 'krakenite', settings: 'task')
      expect(SmeltDeeds.read_args(%w[krakenite])[:settings]).to be_nil
    end

    it 'reports a settings= that is not a settings name' do
      expect(SmeltDeeds.read_args(%w[krakenite settings=../task])[:error]).to eq('Could not read settings=../task')
    end

    it 'reads merge as a flag, not the material' do
      expect(SmeltDeeds.read_args(%w[merge kadepa from=7])).to include(material: 'kadepa', merge: true, from: '7')
    end

    it 'reads roll as a flag, not the material' do
      expect(SmeltDeeds.read_args(%w[haralun roll])).to include(material: 'haralun', roll: true)
    end

    it 'reads pack and alloys as flags, not as the material' do
      expect(SmeltDeeds.read_args(%w[glaes pack alloys])).to include(material: 'glaes', pack: true, alloys: true)
    end
  end

  describe '#check_args (before anything is touched)' do
    before { $test_data.items = OpenStruct.new(metal_types: ['damite', 'gold', 'yellow gold']) }

    def run_with(words)
      smelter = SmeltDeeds.new(words)
      expect(smelter).not_to receive(:snapshot)
      expect { smelter.run }.to raise_error(SystemExit)
      smelter
    end

    it 'stops with the usage on a second word that is not part of a known metal' do
      run_with(%w[damite dyr])
      expect(displayed_messages).to include(a_string_starting_with('Usage: ;smelt-deeds'),
                                            'Could not read damite dyr. Stopping.')
    end

    it 'stops on a from= that is not an id instead of taking every container' do
      run_with(%w[damite from=rucksack])
      expect(displayed_messages).to include('Could not read from=rucksack. Stopping.')
    end

    it 'takes a material of two words when it is a known metal' do
      smelter = SmeltDeeds.new(%w[yellow gold])
      expect { smelter.send(:check_args) }.not_to raise_error
    end

    it 'stops on refine without pack instead of smelting the plain way' do
      run_with(%w[damite refine])
      expect(displayed_messages).to include('refine works only with pack (;smelt-deeds <material> pack refine). Stopping.')
    end

    # merge ran first and ignored pack (and refine) without a word.
    it 'stops on merge with pack instead of merging the plain way' do
      run_with(%w[damite merge pack refine])
      expect(displayed_messages).to include('merge and pack are separate modes; use one. Stopping.')
    end

    it 'takes refine with pack' do
      expect { SmeltDeeds.new(%w[damite pack refine]).send(:check_args) }.not_to raise_error
    end
  end

  describe '.names_material?' do
    it 'matches the material as a whole word' do
      expect(SmeltDeeds.names_material?('a medium kiralan lump', 'kiralan')).to be true
      expect(SmeltDeeds.names_material?('a bar silversteel deed', 'silversteel')).to be true
    end

    it 'does not find steel inside silversteel or icesteel' do
      expect(SmeltDeeds.names_material?('a huge silversteel bar', 'steel')).to be false
      expect(SmeltDeeds.names_material?('an icesteel ingot', 'steel')).to be false
      expect(SmeltDeeds.names_material?('a steel ingot', 'steel')).to be true
    end

    it 'is false for an empty material' do
      expect(SmeltDeeds.names_material?('a steel ingot', '')).to be false
    end
  end

  describe '.deed_for?' do
    let(:deed) { item.new(id: 'd', noun: 'deed', name: 'a bar silversteel deed') }

    it 'reads the material from the deeded item first' do
      bar = item.new(noun: 'bar', name: 'a huge silversteel bar', adjective: 'silversteel')
      expect(SmeltDeeds.deed_for?(deed, bar, 'silversteel')).to be true
      lump = item.new(noun: 'lump', name: 'a medium damite lump', adjective: 'damite')
      expect(SmeltDeeds.deed_for?(deed, lump, 'silversteel')).to be false
    end

    it 'falls back to the deed name when the feed lists nothing inside' do
      expect(SmeltDeeds.deed_for?(deed, nil, 'silversteel')).to be true
      expect(SmeltDeeds.deed_for?(item.new(noun: 'deed', name: 'a deed for a medium kiralan lump'), nil, 'damite'))
        .to be false
    end

    it 'gives a deed to the longer metal its name holds: a yellow gold nugget is not gold' do
      metals = ['gold', 'yellow gold']
      nugget = item.new(noun: 'nugget', name: 'a yellow gold nugget', adjective: 'gold')
      expect(SmeltDeeds.deed_for?(deed, nugget, 'gold', metals)).to be false
      expect(SmeltDeeds.deed_for?(deed, nugget, 'yellow gold', metals)).to be true
      expect(SmeltDeeds.deed_for?(deed, item.new(noun: 'nugget', name: 'a gold nugget', adjective: 'gold'), 'gold', metals))
        .to be true
      expect(SmeltDeeds.deed_for?(item.new(noun: 'deed', name: 'a deed for a yellow gold nugget'), nil, 'gold', metals))
        .to be false
    end
  end

  describe '.select_deeds' do
    let(:items) do
      [
        item.new(id: 'pack', noun: 'pack', name: "a scuffed traveler's pack", relation: 'worn', parent_id: 'player'),
        item.new(id: 'ruck', noun: 'rucksack', name: 'a leather rucksack', relation: 'in', parent_id: 'pack'),
        item.new(id: 'eddy', noun: 'eddy', name: 'a swirling eddy', relation: 'worn', parent_id: 'player'),
        item.new(id: 'duffel', noun: 'duffel', name: 'a duffel', relation: 'in', parent_id: 'eddy'),
        item.new(id: 'reg', noun: 'register', name: 'a deed register', relation: 'in', parent_id: 'pack'),
        # damite in the pack, in the rucksack, loose in the eddy
        item.new(id: 'd1', noun: 'deed', name: 'a lump damite deed', relation: 'in', parent_id: 'pack'),
        item.new(id: 'm1', noun: 'lump', name: 'a medium damite lump', adjective: 'damite', relation: 'in',
                 parent_id: 'd1'),
        item.new(id: 'd2', noun: 'deed', name: 'a deed', relation: 'in', parent_id: 'ruck'),
        item.new(id: 'm2', noun: 'ingot', name: 'a damite ingot', adjective: 'damite', relation: 'in',
                 parent_id: 'd2'),
        item.new(id: 'd3', noun: 'deed', name: 'a lump damite deed', relation: 'in', parent_id: 'eddy'),
        # damite out of reach: in a register, in a container in the eddy, in hand
        item.new(id: 'd4', noun: 'deed', name: 'a lump damite deed', relation: 'in', parent_id: 'reg'),
        item.new(id: 'd5', noun: 'deed', name: 'a lump damite deed', relation: 'in', parent_id: 'duffel'),
        item.new(id: 'd6', noun: 'deed', name: 'a lump damite deed', relation: 'righthand', parent_id: 'player'),
        # other metals, and a damite lump that is not deeded
        item.new(id: 'd7', noun: 'deed', name: 'a deed', relation: 'in', parent_id: 'pack'),
        item.new(id: 'm7', noun: 'bar', name: 'a huge kiralan bar', adjective: 'kiralan', relation: 'in',
                 parent_id: 'd7'),
        item.new(id: 'l8', noun: 'lump', name: 'a large damite lump', adjective: 'damite', relation: 'in',
                 parent_id: 'pack')
      ]
    end
    let(:by_id) { items.to_h { |i| [i.id, i] } }

    it 'takes carried deeds of the material, including one loose in the eddy' do
      expect(SmeltDeeds.select_deeds(items, by_id, 'damite').map(&:id)).to eq(%w[d1 d3])
    end

    it 'leaves deeds in registers, in containers in the eddy, in hand, and other metals alone' do
      ids = SmeltDeeds.select_deeds(items, by_id, 'damite').map(&:id)
      expect(ids).not_to include('d4', 'd5', 'd6', 'd7', 'l8')
      expect(SmeltDeeds.select_deeds(items, by_id, 'kiralan').map(&:id)).to eq(%w[d7])
    end

    it 'never takes an ingot deed in the plain run' do
      expect(SmeltDeeds.select_deeds(items, by_id, 'damite').map(&:id)).not_to include('d2')
      expect(SmeltDeeds.ingot_deed?(item.new(noun: 'deed', name: 'a deed for a damite ingot'), nil)).to be true
      expect(SmeltDeeds.ingot_deed?(item.new(noun: 'deed', name: 'a lump damite deed'), nil)).to be false
    end

    it 'with ingots: true takes only the ingot deeds of the material' do
      expect(SmeltDeeds.select_deeds(items, by_id, 'damite', ingots: true).map(&:id)).to eq(%w[d2])
    end

    it 'with from= takes only deeds inside that container' do
      expect(SmeltDeeds.select_deeds(items, by_id, 'damite', from: 'ruck')).to be_empty
      expect(SmeltDeeds.select_deeds(items, by_id, 'damite', from: 'pack').map(&:id)).to eq(%w[d1])
    end

    it 'finds nothing for a from= container holding no deed of the material' do
      expect(SmeltDeeds.select_deeds(items, by_id, 'kiralan', from: 'ruck')).to be_empty
    end
  end

  describe '#metals_with_deeds (a run without a material)' do
    let(:smelter) { SmeltDeeds.new([]) }
    let(:items) do
      pack = item.new(id: 'pack', noun: 'pack', name: 'a pack', relation: 'worn', parent_id: 'player')
      deed = lambda do |id, metal|
        item.new(id: id, noun: 'deed', name: "a lump #{metal} deed", relation: 'in', parent_id: 'pack')
      end
      [pack, deed.call('a', 'damite'), deed.call('b', 'damite'), deed.call('c', 'kiralan'),
       deed.call('d', 'steel'), deed.call('e', 'steel')]
    end

    before do
      $test_data.items = OpenStruct.new(metal_types: %w[damite kiralan steel])
      smelter.instance_variable_set(:@items, items)
      smelter.instance_variable_set(:@by_id, items.to_h { |i| [i.id, i] })
    end

    it 'takes each metal with two or more deeds, leaving out a single deed and the alloy metals' do
      expect(smelter.send(:metals_with_deeds)).to eq(%w[damite])
    end

    it 'counts yellow gold deeds for yellow gold only, so no deed is in two groups' do
      $test_data.items = OpenStruct.new(metal_types: ['gold', 'yellow gold'])
      pack = item.new(id: 'pack', noun: 'pack', name: 'a pack', relation: 'worn', parent_id: 'player')
      golds = %w[y1 y2].flat_map do |id|
        [item.new(id: id, noun: 'deed', name: 'a deed', relation: 'in', parent_id: 'pack'),
         item.new(id: "#{id}n", noun: 'nugget', name: 'a yellow gold nugget', adjective: 'gold', relation: 'in',
                  parent_id: id)]
      end
      all = [pack] + golds
      smelter.instance_variable_set(:@items, all)
      smelter.instance_variable_set(:@by_id, all.to_h { |i| [i.id, i] })
      expect(smelter.send(:metals_with_deeds)).to eq(['yellow gold'])
    end
  end

  describe '.can_put_in?' do
    it 'refuses the eddy, the portal and autolooters' do
      [item.new(noun: 'eddy', name: 'a swirling eddy'), item.new(noun: 'portal', name: 'a portal'),
       item.new(noun: 'lootsack', name: 'a heavy Imperial weave cloth lootsack'),
       item.new(noun: 'lootbelt', name: 'a morgawr-scale leather lootbelt')]
        .each { |c| expect(SmeltDeeds.can_put_in?(c)).to be(false), c.name }
    end

    it 'takes an ordinary container, and refuses one not in the feed' do
      expect(SmeltDeeds.can_put_in?(item.new(noun: 'rucksack', name: 'a leather rucksack'))).to be true
      expect(SmeltDeeds.can_put_in?(nil)).to be false
    end
  end

  describe '.packet_ids' do
    it 'lists carried deed packets first, then other packets, never one in the eddy' do
      items = [
        item.new(id: 'pack', noun: 'pack', name: 'a pack', relation: 'worn', parent_id: 'player'),
        item.new(id: 'eddy', noun: 'eddy', name: 'a swirling eddy', relation: 'worn', parent_id: 'player'),
        item.new(id: 'p1', noun: 'packet', name: 'a seed packet', relation: 'in', parent_id: 'pack'),
        item.new(id: 'p2', noun: 'packet', name: 'a packet of deed claim forms', relation: 'in', parent_id: 'pack'),
        item.new(id: 'p3', noun: 'packet', name: 'a packet of deed claim forms', relation: 'in', parent_id: 'eddy')
      ]
      expect(SmeltDeeds.packet_ids(items, items.to_h { |i| [i.id, i] })).to eq(%w[p2 p1])
    end
  end

  describe '.crucible_in' do
    it 'finds the crucible among room objects by noun' do
      objs = [obj.new(id: '1', noun: 'anvil'), obj.new(id: '2', noun: 'crucible')]
      expect(SmeltDeeds.crucible_in(objs).id).to eq('2')
    end

    it 'is nil when there is none (or no room objects at all)' do
      expect(SmeltDeeds.crucible_in([obj.new(id: '1', noun: 'anvil')])).to be_nil
      expect(SmeltDeeds.crucible_in(nil)).to be_nil
    end
  end

  describe '.crucible_ref' do
    it 'names a crucible room object by id' do
      objs = [obj.new(id: '9', noun: 'bucket', name: 'bucket'), obj.new(id: '42', noun: 'crucible', name: 'crucible')]
      expect(SmeltDeeds.crucible_ref(objs, 'whatever')).to eq('#42')
    end

    it 'falls back to the word crucible when only the room description has one' do
      text = 'Over the firepit, a blackened granite crucible hangs by stout chains.'
      expect(SmeltDeeds.crucible_ref([obj.new(id: '9', noun: 'bucket', name: 'bucket')], text)).to eq('crucible')
    end

    it 'is nil with no crucible object and none in the description' do
      expect(SmeltDeeds.crucible_ref([], 'A plain stone room.')).to be_nil
      expect(SmeltDeeds.crucible_ref(nil, nil)).to be_nil
    end
  end

  describe '.crafting_town' do
    let(:settings) { OpenStruct.new(hometown: 'Shard', force_crafting_town: 'Crossing') }

    it 'is the town DRCC.crafting_hometown picks (force_crafting_town over hometown)' do
      allow(DRCC).to receive(:crafting_hometown).with(settings).and_return('Crossing')
      expect(SmeltDeeds.crafting_town(settings)).to eq('Crossing')
    end
  end

  describe '.tap_result' do
    it 'tells the three known tap replies apart' do
      expect(SmeltDeeds.tap_result('You pick up a medium damite lump')).to eq(:in_hand)
      expect(SmeltDeeds.tap_result('The worker explains that')).to eq(:too_new)
      expect(SmeltDeeds.tap_result('The ingot rests safely at your feet')).to eq(:at_feet)
    end

    it 'is unknown for anything else, including a timeout' do
      expect(SmeltDeeds.tap_result('What were you referring to?')).to eq(:unknown)
      expect(SmeltDeeds.tap_result('')).to eq(:unknown)
    end
  end

  describe '.put_result' do
    it 'tells a put from a full crucible, and anything else is unknown' do
      expect(SmeltDeeds.put_result('You put your lump in the crucible.')).to eq(:ok)
      expect(SmeltDeeds.put_result('Putting that much metal into the crucible at once would be dangerous'))
        .to eq(:full)
      expect(SmeltDeeds.put_result('What were you referring to?')).to eq(:unknown)
      expect(SmeltDeeds.put_result('')).to eq(:unknown)
    end
  end

  describe '.crucible_empty?' do
    it 'is true only for the empty answer' do
      expect(SmeltDeeds.crucible_empty?('There is nothing in there.')).to be true
      expect(SmeltDeeds.crucible_empty?('In the granite crucible you see a medium glaes fragment.')).to be false
      expect(SmeltDeeds.crucible_empty?('')).to be false
    end
  end

  describe '.phk_ok?' do
    it 'is true with Platinum Hands of Kertigen up for 10 minutes or more' do
      expect(SmeltDeeds.phk_ok?('Platinum Hands of Kertigen' => 10)).to be true
      expect(SmeltDeeds.phk_ok?('Platinum Hands of Kertigen' => 45, 'Other' => 1)).to be true
    end

    it 'is false when it is down or under 10 minutes' do
      expect(SmeltDeeds.phk_ok?('Platinum Hands of Kertigen' => 9)).to be false
      expect(SmeltDeeds.phk_ok?('Other' => 99)).to be false
      expect(SmeltDeeds.phk_ok?(nil)).to be false
    end
  end

  describe '#ensure_phk' do
    let(:smelter) { SmeltDeeds.new(%w[damite]) }

    it 'casts nothing for a character who is not a Trader' do
      allow(DRStats).to receive(:guild).and_return('Cleric')
      expect(DRC).not_to receive(:wait_for_script_to_complete)
      smelter.send(:ensure_phk)
    end

    context 'with a Trader whose PHK is down' do
      let(:phk) { { 'abbrev' => 'phk', 'mana' => 20, 'recast' => 6 } }

      before do
        allow(DRStats).to receive(:guild).and_return('Trader')
        allow(DRSpells).to receive(:active_spells).and_return({})
      end

      it 'casts it with the PHK entry of whichever waggle set lists it (no set named phk needed)' do
        $test_settings = OpenStruct.new(waggle_sets: { 'default' => { 'Ease Burden' => {} }, 'forge' => { 'Platinum Hands of Kertigen' => phk } })
        expect(DRCA).to receive(:cast_spells).with({ 'Platinum Hands of Kertigen' => phk.merge('recast' => 99) }, $test_settings, nil)
        smelter.send(:ensure_phk)
        expect(phk['recast']).to eq(6)
      end

      it 'says once that no waggle set lists it, and casts nothing' do
        $test_settings = OpenStruct.new(waggle_sets: { 'default' => { 'Ease Burden' => {} }, 'khri' => ['Khri Focus'] })
        expect(DRCA).not_to receive(:cast_spells)
        2.times { smelter.send(:ensure_phk) }
        expect(displayed_messages.grep(/no waggle set lists it/).size).to eq(1)
      end
    end
  end

  describe '.merge_plan' do
    it 'packs two part ingots into one crucible (kadepa 92 + 78)' do
      expect(SmeltDeeds.merge_plan('a' => 92, 'b' => 78)).to eq([%w[a b]])
    end

    it 'never goes over 210 volumes and packs largest first' do
      vols = { 'a' => 150, 'b' => 100, 'c' => 60, 'd' => 50, 'e' => 110 }
      plan = SmeltDeeds.merge_plan(vols)
      expect(plan.map { |g| g.sum { |id| vols[id] } }).to all(be <= 210)
      expect(plan).to eq([%w[a c], %w[e b]])
    end

    it 'leaves full ingots, unread ones and a lone leftover alone' do
      expect(SmeltDeeds.merge_plan('full' => 210, 'x' => nil, 'solo' => 120, 'big' => 200)).to eq([])
    end

    it 'caps a crucible at 22 pieces' do
      plan = SmeltDeeds.merge_plan((1..30).to_h { |i| ["i#{i}", 1] })
      expect(plan.map(&:size)).to eq([22, 8])
    end
  end

  describe '.deed_volume' do
    it 'reads the volume from a deed, or nil' do
      text = 'A deed for a damite ingot reads: | --=== Metallurgical Properties ===-- | ' \
             'Quality:       91 (very pure) | Volume:       210 | Hardness:      40'
      expect(SmeltDeeds.deed_volume(text)).to eq(210)
      expect(SmeltDeeds.deed_volume('You see nothing special.')).to be_nil
    end
  end

  describe 'merge mode' do
    let(:pack) { item.new(id: 'pack', noun: 'pack', name: 'a pack', relation: 'worn', parent_id: 'player') }
    let(:eddy) { item.new(id: 'eddy', noun: 'eddy', name: 'a swirling eddy', relation: 'worn', parent_id: 'player') }
    let(:young) { item.new(id: '71', noun: 'deed', name: 'an ingot kadepa deed', relation: 'in', parent_id: 'pack') }
    let(:loose) { item.new(id: '72', noun: 'deed', name: 'an ingot kadepa deed', relation: 'in', parent_id: 'eddy') }

    def smelter_with(words)
      smelter = SmeltDeeds.new(words)
      smelter.instance_variable_set(:@items, [pack, eddy, young, loose])
      smelter.instance_variable_set(:@by_id, { 'pack' => pack, 'eddy' => eddy, '71' => young, '72' => loose })
      smelter
    end

    def too_new_then(smelter, times, result)
      calls = 0
      allow(smelter).to receive(:tap_deed) do
        calls += 1
        if calls <= times
          smelter.instance_variable_get(:@counts)[:too_new] += 1
          nil
        else
          result
        end
      end
    end

    it 'taps once more at the 10-minute mark, after the last wait' do
      smelter = smelter_with(%w[kadepa merge])
      too_new_then(smelter, 20, '88')
      expect(smelter).to receive(:pause).with(30).exactly(20).times
      expect(smelter.send(:tap_waiting, young)).to eq('88')
    end

    it 'stops after the tap at the 10-minute mark is still too soon' do
      smelter = smelter_with(%w[kadepa merge])
      too_new_then(smelter, 21, '88')
      expect(smelter).to receive(:pause).with(30).exactly(20).times
      expect { smelter.send(:tap_waiting, young) }.to raise_error(SystemExit)
    end

    it 'waits out a deed too new to tap instead of leaving the group half loaded' do
      smelter = smelter_with(%w[kadepa merge])
      calls = 0
      allow(smelter).to receive(:tap_deed) do
        calls += 1
        if calls < 3
          smelter.instance_variable_get(:@counts)[:too_new] += 1
          nil
        else
          '88'
        end
      end
      expect(smelter).to receive(:pause).with(30).twice
      expect(smelter.send(:tap_waiting, young)).to eq('88')
    end

    it 'stops, naming what is already in the crucible, when a deed cannot be tapped for another reason' do
      smelter = smelter_with(%w[kadepa merge])
      smelter.instance_variable_set(:@in_crucible, %w[61])
      allow(smelter).to receive(:tap_deed).and_return(nil)
      expect { smelter.send(:tap_waiting, young) }.to raise_error(SystemExit)
      expect(displayed_messages).to include(a_string_starting_with('Already in the crucible, not smelted: #61.'))
    end

    context 'with dry' do
      let(:smelter) { smelter_with(%w[kadepa merge dry]) }
      let(:rod) { obj.new(id: '40', noun: 'rod', name: 'stirring rod') }
      let(:none) { obj.new(id: nil, noun: nil, name: 'Empty') }

      before do
        allow(smelter).to receive(:read_deed).and_return('Volume: 90')
        allow(DRC).to receive(:bput).with('put #71 in #pack', any_args).and_return('You put your deed in your pack.')
        allow(GameObj).to receive(:right_hand).and_return(rod)
        allow(GameObj).to receive(:left_hand).and_return(none)
      end

      it 'keeps what is held and reads with the free hand' do
        expect(DRCI).not_to receive(:stow_hands)
        expect(DRCI).to receive(:get_item?).with('#71').twice.and_return(true)
        allow(smelter).to receive(:echo)
        smelter.send(:merge_ingots, [young, young])
      end

      it 'stops before moving anything when both hands are full' do
        allow(GameObj).to receive(:left_hand).and_return(obj.new(id: '41', noun: 'sword', name: 'sword'))
        expect(DRCI).not_to receive(:stow_hands)
        expect(DRCI).not_to receive(:get_item?)
        expect { smelter.send(:merge_ingots, [young, young]) }.to raise_error(SystemExit)
      end

      it 'does not read (or move) a deed whose container takes nothing back: the eddy, an autolooter' do
        sack = item.new(id: 'ls', noun: 'lootsack', name: 'a cloth lootsack', relation: 'worn', parent_id: 'player')
        looted = item.new(id: '73', noun: 'deed', name: 'an ingot kadepa deed', relation: 'in', parent_id: 'ls')
        smelter.instance_variable_get(:@by_id)['ls'] = sack
        expect(DRCI).to receive(:get_item?).with('#71').and_return(true)
        expect(DRCI).not_to receive(:get_item?).with('#72', 'portal')
        expect(DRCI).not_to receive(:get_item?).with('#73')
        expect(DRCI).not_to receive(:stow_item?)
        smelter.send(:merge_ingots, [young, loose, looted])
        expect(displayed_messages).to include(a_string_including('(#72): not read under dry'),
                                              a_string_including('(#73): not read under dry'))
      end
    end
  end

  describe '.roll_fits?' do
    it 'fits while the load stays at or under 210 volumes and under 22 pieces' do
      expect(SmeltDeeds.roll_fits?(205, 10, 5)).to be true
      expect(SmeltDeeds.roll_fits?(206, 10, 5)).to be false
      expect(SmeltDeeds.roll_fits?(100, 22, 1)).to be false
      expect(SmeltDeeds.roll_fits?(0, 0, 5)).to be true
    end
  end

  # The roll loop against a simulated forge: volumes only.
  describe 'roll mode loop' do
    def run_roll(smelter, vols)
      deed_s = Struct.new(:id, :name, :parent_id, keyword_init: true)
      ing_s = Struct.new(:id, :noun, :name, keyword_init: true)
      deeds = vols.each_with_index.map { |_v, i| deed_s.new(id: "d#{i}", name: 'a deed', parent_id: 'pack') }
      vol_of = deeds.zip(vols).to_h { |d, v| [d.id, v] }
      ingot_vol = {}
      crucible = 0
      count = 0
      hand = nil
      deeded = []
      seq = 0
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, reach_crucible: '#900')
      %i[check_tools put_away_packet hold_packet ensure_phk echo get_deed put_back].each { |m| allow(smelter).to receive(m) }
      allow(DRCI).to receive(:stow_hands).and_return(true)
      allow(smelter).to receive(:read_deed) { |id| "Volume: #{vol_of.fetch(id.to_s)}" }
      allow(smelter).to receive(:tap_held) { |deed| "p#{deed.id}" }
      allow(smelter).to receive(:put_in_crucible) do |piece, _c, _n|
        crucible += piece.start_with?('pd') ? vol_of.fetch(piece.delete_prefix('p')) : ingot_vol.fetch(piece)
        count += 1
        true
      end
      allow(DRC).to receive(:wait_for_script_to_complete).with('smelt') do
        raise "crucible at #{crucible} volumes, #{count} pieces" if crucible > 210 || count > 22

        hand = "i#{seq += 1}"
        ingot_vol[hand] = crucible
        crucible = 0
        count = 0
      end
      allow(smelter).to receive(:held_items) { hand ? [ing_s.new(id: hand, noun: 'ingot', name: 'ingot')] : [] }
      allow(DRCI).to receive(:stow_item?) do
        hand = nil
        true
      end
      allow(DRCI).to receive(:get_item?) { |ref| hand = ref.delete_prefix('#') }
      allow(smelter).to receive(:deed_ingot) do
        deeded << ingot_vol.fetch(hand)
        hand = nil
      end
      smelter.send(:smelt_roll, deeds)
      deeded
    end

    it 'tops a carried 208-volume ingot up to 210 instead of deeding it short' do
      # 22 pieces of 189 + 19 = 208 fill the first load; two 1-volume nuggets follow.
      expect(run_roll(SmeltDeeds.new(%w[kadepa roll]), [9] * 21 + [19, 1, 1, 7])).to eq([210, 7])
    end

    it 'names the undeeded carried ingot when it stops' do
      smelter = SmeltDeeds.new(%w[kadepa roll])
      smelter.instance_variable_get(:@loose)['i1'] = 150
      expect { smelter.send(:finish, 'Stopping.') }.to raise_error(SystemExit)
      expect(displayed_messages).to include('Undeeded ingot(s) stowed: #i1 (150 volumes).')
    end
  end

  describe '.pack_pick' do
    pile = [{ vol: 150, cuttable: true }, { vol: 60, cuttable: true }, { vol: 5, cuttable: false }]

    it 'takes a raw piece that fits whole first (only an ingot can be cut), then the largest ingot that fits' do
      expect(SmeltDeeds.pack_pick(pile, 210)).to eq([:whole, pile[2]])
      expect(SmeltDeeds.pack_pick(pile[0..1], 210)).to eq([:whole, pile[0]])
      expect(SmeltDeeds.pack_pick(pile, 60)).to eq([:whole, pile[2]])
    end

    it 'keeps the last slot of a crucible for an ingot while there is one' do
      expect(SmeltDeeds.pack_pick(pile, 100, last_slot: true)).to eq([:whole, pile[1]])
      expect(SmeltDeeds.pack_pick([{ vol: 5, cuttable: false }], 100, last_slot: true)).to eq([:whole, { vol: 5, cuttable: false }])
    end

    it 'cuts the largest ingot when nothing fits whole' do
      expect(SmeltDeeds.pack_pick(pile, 4)).to eq([:cut, pile[0]])
    end

    it 'never cuts a raw piece, and gives up when nothing can be used' do
      expect(SmeltDeeds.pack_pick([{ vol: 9, cuttable: false }], 4)).to be_nil
      expect(SmeltDeeds.pack_pick([], 4)).to be_nil
    end
  end

  describe '.alloy?' do
    it 'sees an alloy by its metal shares, and a pure deed as not one' do
      expect(SmeltDeeds.alloy?('Volume: 27 | 67.00% Damite, 33.00% Gold')).to be true
      expect(SmeltDeeds.alloy?('Volume: 210 | This ingot is certified pure by the MAMAS Company.')).to be false
    end
  end

  describe '.impure?' do
    # Deed texts as read_deed returns them (lines stripped, joined with ' | '), cut to the lines that matter, verbatim
    # from the game: DR-Saelia/2026/12/2026-12-04_14-41-13.xml:18195-18216 (an alloy), 2026-12-02_11-46-41.xml:37332-37353
    # (a pure ingot), DR-Fidon/2026/12/2026-12-04_05-24-01.xml:14841-14858 (a nugget).
    let(:alloy_deed) do
      'A deed for a platinum ingot reads: | Quality:       99 (extremely pure) | Volume:       44 | ' \
        'The metal appears to be composed of: 1.00% vardite, 98.06% platinum, and 0.93% gold.'
    end
    let(:pure_deed) do
      'A deed for a darkstone ingot reads: | Quality:       90 (somewhat pure) | Volume:       26 | ' \
        'This ingot is certified pure by the MAMAS Company.'
    end
    let(:nugget_deed) do
      'A deed for a tiny silver nugget reads: | Volume:       1 | This ingot is certified pure by the MAMAS Company.'
    end

    it 'sees lower-case metal shares in deed text as an alloy (deeds print "1.00% vardite")' do
      expect(SmeltDeeds.impure?(alloy_deed, true)).to be true
      expect(SmeltDeeds.alloy?(alloy_deed)).to be true
    end

    it 'takes an ingot deed as pure only when it says certified pure' do
      expect(SmeltDeeds.impure?(pure_deed, true)).to be false
      # The same read without its last line: no share and no certificate.
      expect(SmeltDeeds.impure?(pure_deed.sub(' | This ingot is certified pure by the MAMAS Company.', ''), true)).to be true
    end

    it 'does not ask a raw piece to say certified pure' do
      expect(SmeltDeeds.impure?(nugget_deed, false)).to be false
      expect(SmeltDeeds.impure?(nugget_deed.sub(' | This ingot is certified pure by the MAMAS Company.', ''), false)).to be false
      expect(SmeltDeeds.impure?(alloy_deed, false)).to be true
    end
  end

  describe '#pack_pieces' do
    # Verbatim deed lines, as in the .impure? examples above.
    let(:alloy_deed) do
      'A deed for a platinum ingot reads: | Quality:       99 (extremely pure) | Volume:       44 | ' \
        'The metal appears to be composed of: 1.00% vardite, 98.06% platinum, and 0.93% gold.'
    end
    let(:pure_deed) do
      'A deed for a darkstone ingot reads: | Quality:       90 (somewhat pure) | Volume:       26 | ' \
        'This ingot is certified pure by the MAMAS Company.'
    end

    it 'skips a deed whose text shows metal shares in lower case, and reads quality' do
      smelter = SmeltDeeds.new(%w[platinum pack])
      deeds = [OpenStruct.new(id: '1', name: 'a ingot platinum deed'), OpenStruct.new(id: '2', name: 'a ingot platinum deed')]
      texts = { '1' => alloy_deed, '2' => pure_deed }
      smelter.instance_variable_set(:@items, [])
      allow(smelter).to receive(:read_deeds).and_return(deeds.map { |d| [d, texts[d.id]] })
      allow(SmeltDeeds).to receive(:ingot_deed?).and_return(true)
      expect(smelter.send(:pack_pieces, deeds).map { |p| [p[:vol], p[:quality]] }).to eq([[26, 90]])
      expect(displayed_messages).to include(a_string_starting_with('a ingot platinum deed (#1) is an alloy or not certified pure'))
    end

    # read_deed gives '' when READ gets no answer within its timeout, and only
    # the first line when the reply is cut off: neither has a Volume line.
    ['', 'A deed for a darkstone ingot reads:'].each do |unread|
      it "stops on a deed READ did not answer (#{unread.inspect}) instead of calling it an alloy" do
        smelter = SmeltDeeds.new(%w[darkstone pack])
        deed = OpenStruct.new(id: '1', name: 'a ingot darkstone deed')
        smelter.instance_variable_set(:@items, [])
        allow(smelter).to receive(:read_deeds).and_return([[deed, unread]])
        allow(SmeltDeeds).to receive(:ingot_deed?).and_return(true)
        expect { smelter.send(:pack_pieces, [deed]) }.to raise_error(SystemExit)
        expect(displayed_messages).to include(a_string_starting_with('No volume on a ingot darkstone deed (#1)'))
        expect(displayed_messages).not_to include(a_string_including('alloy'))
      end
    end

    it 'takes the deeds again with alloys' do
      smelter = SmeltDeeds.new(%w[platinum pack alloys])
      deed = OpenStruct.new(id: '1', name: 'a ingot platinum deed')
      smelter.instance_variable_set(:@items, [])
      allow(smelter).to receive(:read_deeds).and_return([[deed, alloy_deed]])
      allow(SmeltDeeds).to receive(:ingot_deed?).and_return(true)
      expect(smelter.send(:pack_pieces, [deed]).map { |p| p[:vol] }).to eq([44])
    end
  end

  describe '.deed_quality' do
    it 'reads the quality printed on a deed' do
      # DR-Saelia/2026/12/2026-12-02_11-46-41.xml:37338-37345, as read_deed joins it.
      expect(SmeltDeeds.deed_quality('--=== Crafted Item Properties ===-- | Quality:       90 (of exceptional quality) | ' \
                                     '--=== Metallurgical Properties ===-- | Quality:       90 (somewhat pure) | Volume:       26')).to eq(90)
      expect(SmeltDeeds.deed_quality('nothing')).to be_nil
    end
  end

  describe '.refine_plan' do
    it 'never puts a piece at quality 99 in a refine crucible' do
      pieces = [{ vol: 210, quality: 87 }, { vol: 88, quality: 99 }, { vol: 129, quality: 90 }]
      plan = SmeltDeeds.refine_plan(pieces)
      expect(plan.flatten.map { |p| p[:quality] }).not_to include(99)
      expect(plan.flatten.size).to eq(2)
    end

    it 'groups below-99 pieces into crucibles of at most 210 volumes, largest first' do
      pieces = [100, 96, 200, 129, 210].map { |v| { vol: v, quality: 88 } }
      plan = SmeltDeeds.refine_plan(pieces)
      expect(plan.map { |g| g.sum { |p| p[:vol] } }).to all(be <= 210)
      expect(plan.map { |g| g.map { |p| p[:vol] } }).to eq([[210], [200], [129], [100, 96]])
    end

    it 'keeps a crucible under 22 pieces, and refines a piece of unknown quality' do
      plan = SmeltDeeds.refine_plan(Array.new(30) { { vol: 1, quality: 50 } })
      expect(plan.map(&:size)).to eq([21, 9])
      expect(SmeltDeeds.refine_plan([{ vol: 5, quality: nil }]).size).to eq(1)
    end
  end

  describe '#refine_groups' do
    let(:smelter) { SmeltDeeds.new(%w[platinum pack refine]) }
    let(:settings) { OpenStruct.new(crafting_container: 'duffel bag') }

    before { smelter.instance_variable_set(:@loose, {}) }

    it 'refines each group into one ingot that takes the group\'s place, with its counted volume and quality 99' do
      pieces = [{ deed: :a, vol: 100, quality: 89 }, { deed: :b, vol: 96, quality: 86 }, { deed: :c, vol: 88, quality: 99 }]
      plan = SmeltDeeds.refine_plan(pieces)
      ingot = obj.new(id: '900', noun: 'ingot', name: 'platinum ingot')
      allow(smelter).to receive_messages(reach_crucible: '#1', cutter_here?: true, pack_to_hand: '5', put_in_crucible: true, held_items: [ingot])
      %i[ensure_flux put_away_packet ensure_phk].each { |m| allow(smelter).to receive(m) }
      allow(smelter).to receive(:analyze_ingot).and_return(['This appears to be a type of refined metal ingot that is masterfully-crafted (13/13).'])
      expect(DRC).to receive(:wait_for_script_to_complete).with('smelt', ['refine']).once
      allow(smelter).to receive(:count_ingot).with('900').and_return(181)
      expect(DRCI).to receive(:stow_item?).with('#900').and_return(true)
      expect(smelter).not_to receive(:deed_ingot)
      smelter.send(:refine_groups, plan, pieces, settings)
      expect(pieces.map { |p| [p[:vol], p[:quality]] }).to contain_exactly([88, 99], [181, 99])
      expect(pieces.find { |p| p[:vol] == 181 }[:id]).to eq('900')
      expect(smelter.instance_variable_get(:@loose)).to eq('900' => 181)
      # One crucible: flux for every pass refine_to_top allows.
      expect(smelter).to have_received(:ensure_flux).with(anything, 4).once
    end

    it 'deeds a refined ingot too heavy to stow, and keeps the deed as the piece' do
      pieces = [{ deed: :a, vol: 100, quality: 89 }]
      ingot = obj.new(id: '900', noun: 'ingot', name: 'platinum ingot')
      allow(smelter).to receive_messages(reach_crucible: '#1', cutter_here?: true, pack_to_hand: '5', put_in_crucible: true, held_items: [ingot], count_ingot: 92)
      %i[ensure_flux put_away_packet ensure_phk].each { |m| allow(smelter).to receive(m) }
      allow(smelter).to receive(:analyze_ingot).and_return(['This appears to be a type of refined metal ingot that is masterfully-crafted (13/13).'])
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRCI).to receive(:stow_item?).and_return(false)
      expect(smelter).to receive(:deed_ingot).and_return('D1')
      smelter.send(:refine_groups, SmeltDeeds.refine_plan(pieces), pieces, settings)
      expect(pieces.map { |p| [p[:deed].id, p[:vol], p[:quality]] }).to eq([['D1', 92, 99]])
    end
  end

  describe '#keep_piece' do
    let(:smelter) { SmeltDeeds.new(%w[platinum pack]) }

    before { smelter.instance_variable_set(:@loose, {}) }

    it 'stows a loose ingot it can carry and keeps it as a loose piece' do
      allow(DRCI).to receive(:stow_item?).with('#50').and_return(true)
      expect(smelter).not_to receive(:deed_ingot)
      expect(smelter.send(:keep_piece, '50', 120)).to eq(id: '50', vol: 120, cuttable: true)
      expect(smelter.instance_variable_get(:@loose)).to eq('50' => 120)
    end

    it 'deeds an ingot too heavy to stow, and keeps the deed as the piece' do
      allow(DRCI).to receive(:stow_item?).with('#50').and_return(false)
      smelter.instance_variable_set(:@dest, '4242')
      expect(smelter).to receive(:deed_ingot).and_return('9001')
      piece = smelter.send(:keep_piece, '50', 193, quality: 99)
      expect(piece).to include(vol: 193, cuttable: true, quality: 99)
      expect(piece[:deed]).to have_attributes(id: '9001', parent_id: '4242')
      expect(smelter.instance_variable_get(:@loose)).to be_empty
    end
  end

  describe '#forge_preflight' do
    let(:smelter) { SmeltDeeds.new(%w[platinum pack settings=task]) }
    let(:settings) { OpenStruct.new(hometown: 'Crossing') }

    before do
      allow(smelter).to receive(:load_settings).and_return(settings)
      allow(DRCC).to receive(:private_forge_room).with('Crossing').and_return(16_936)
      $test_data.town = { 'Crossing' => { 'currency' => 'kronars' } }
    end

    # Volcano and Shadow's Reach have private forges but no town data entry (#8700).
    it 'gets no coin and lets an ordinary run use a society crucible when the town data has no currency for the town' do
      plain = SmeltDeeds.new(%w[platinum])
      allow(plain).to receive(:load_settings).and_return(OpenStruct.new(force_crafting_town: 'Volcano'))
      allow(DRCC).to receive(:use_private_forge?).and_return(true)
      allow(DRCC).to receive(:private_forge_room).with('Volcano').and_return(52_505)
      expect(DRCM).not_to receive(:ensure_copper_on_hand)
      plain.send(:forge_preflight)
      expect(displayed_messages).to include("The town data has no currency for Volcano, so the private forge rent can't be paid; using a society crucible.")
    end

    it 'stops pack, which needs the private forge, when the town data has no currency for the town' do
      settings.force_crafting_town = "Shadow's Reach"
      allow(DRCC).to receive(:use_private_forge?).and_return(true)
      allow(DRCC).to receive(:private_forge_room).with("Shadow's Reach").and_return(52_506)
      expect(DRCM).not_to receive(:ensure_copper_on_hand)
      expect { smelter.send(:forge_preflight) }.to raise_error(SystemExit)
      expect(displayed_messages).to include("pack needs the private forge, and the town data has no currency for Shadow's Reach, so its rent can't be paid. Stopping.")
    end

    it 'gets no coin when the crafting town has no private forge' do
      allow(DRCC).to receive(:use_private_forge?).and_return(true)
      allow(DRCC).to receive(:private_forge_room).with('Crossing').and_return(nil)
      expect(DRCM).not_to receive(:ensure_copper_on_hand)
      smelter.send(:forge_preflight)
    end

    it 'does nothing without use_private_forge' do
      allow(DRCC).to receive(:use_private_forge?).and_return(false)
      expect(DRCM).not_to receive(:ensure_copper_on_hand)
      smelter.send(:forge_preflight)
    end

    it 'gets ten rental fees on hand, at the forge_private_forge_cost setting' do
      settings.forge_private_forge_cost = 30_000
      allow(DRCC).to receive(:use_private_forge?).and_return(true)
      expect(DRCM).to receive(:ensure_copper_on_hand).with(300_000, settings, 'Crossing').once.and_return(true)
      smelter.send(:forge_preflight)
      smelter.send(:forge_preflight)
    end

    it 'gets one fee and goes ahead with a warning when ten cannot be had' do
      allow(DRCC).to receive(:use_private_forge?).and_return(true)
      expect(DRCM).to receive(:ensure_copper_on_hand).with(500_000, settings, 'Crossing').ordered.and_return(false)
      expect(DRCM).to receive(:ensure_copper_on_hand).with(50_000, settings, 'Crossing').ordered.and_return(true)
      smelter.send(:forge_preflight)
      expect(displayed_messages).to include(a_string_starting_with('Could not get 500000 copper on hand for the private forge rent and its renewals; getting one fee (50000)'))
    end

    it 'stops when not even one fee can be had' do
      allow(DRCC).to receive(:use_private_forge?).and_return(true)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)
      expect { smelter.send(:forge_preflight) }.to raise_error(SystemExit)
      expect(displayed_messages).to include('Could not get 50000 copper on hand for the private forge rent. Stopping.')
    end
  end

  describe 'the forge pre-flight runs before smelting' do
    it 'runs before refining, even when the metal has only ingot deeds' do
      smelter = SmeltDeeds.new(%w[platinum pack refine])
      pieces = [{ deed: :a, vol: 210, quality: 87 }]
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, pack_pieces: pieces)
      allow(smelter).to receive(:check_tools)
      allow(DRCI).to receive(:stow_hands).and_return(true)
      allow(smelter).to receive(:carry_packet)
      expect(smelter).to receive(:forge_preflight).ordered
      expect(smelter).to receive(:refine_groups).ordered.and_throw(:stop)
      catch(:stop) { smelter.send(:smelt_pack, []) }
    end

    it 'is not run for refine when nothing is below quality 99' do
      smelter = SmeltDeeds.new(%w[platinum pack refine])
      pieces = [{ deed: :a, vol: 210, quality: 99 }, { deed: :b, vol: 210, quality: 99 }]
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, pack_pieces: pieces)
      allow(smelter).to receive(:check_tools)
      expect(smelter).not_to receive(:forge_preflight)
      expect(smelter).not_to receive(:refine_groups)
      smelter.send(:smelt_pack, [])
      expect(displayed_messages).to include('pack: nothing to do.')
    end

    it 'runs before a plain pack loads a crucible' do
      smelter = SmeltDeeds.new(%w[platinum pack])
      pieces = [{ deed: :a, vol: 100 }, { deed: :b, vol: 90 }]
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, pack_pieces: pieces)
      allow(smelter).to receive(:check_tools)
      allow(DRCI).to receive(:stow_hands).and_return(true)
      allow(smelter).to receive(:carry_packet)
      expect(smelter).to receive(:forge_preflight).ordered
      expect(smelter).to receive(:reach_crucible).ordered.and_throw(:stop)
      catch(:stop) { smelter.send(:smelt_pack, []) }
    end

    it 'runs before smelt_all, roll and merge load anything' do
      %w[all roll merge].each do |mode|
        smelter = SmeltDeeds.new(%w[platinum] + (mode == 'all' ? [] : [mode]))
        allow(smelter).to receive(:load_settings).and_return(OpenStruct.new)
        allow(smelter).to receive(:check_tools)
        expect(smelter).to receive(:forge_preflight).and_throw(:stop)
        expect(DRCI).not_to receive(:stow_hands)
        expect(smelter).not_to receive(:hold_packet)
        method = { 'all' => :smelt_all, 'roll' => :smelt_roll, 'merge' => :smelt_merge }[mode]
        catch(:stop) { smelter.send(method, []) }
      end
    end

    it 'never runs on a dry run' do
      smelter = SmeltDeeds.new(%w[platinum pack refine dry])
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, pack_pieces: [{ deed: :a, vol: 210, quality: 87 }])
      allow(smelter).to receive(:check_tools)
      allow(DRCI).to receive(:stow_hands).and_return(true)
      expect(smelter).not_to receive(:forge_preflight)
      smelter.send(:smelt_pack, [])
    end
  end

  describe '#keep_piece at the feet' do
    let(:smelter) { SmeltDeeds.new(%w[platinum pack]) }

    before do
      smelter.instance_variable_set(:@loose, {})
      smelter.instance_variable_set(:@forge_room, 16_936)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 16_936))
    end

    it 'lowers a loose ingot to the feet in the private forge and tracks it by id' do
      expect(DRCI).to receive(:lower_item?).with('#50').and_return(true)
      expect(DRCI).not_to receive(:stow_item?)
      expect(smelter.send(:keep_piece, '50', 193, quality: 99)).to eq(id: '50', vol: 193, cuttable: true, quality: 99)
      expect(smelter.instance_variable_get(:@at_feet)).to eq('50' => 193)
    end

    it 'stows instead once 12 ingots are at the feet' do
      smelter.instance_variable_set(:@at_feet, (1..12).to_h { |i| [i.to_s, 1] })
      expect(DRCI).not_to receive(:lower_item?)
      allow(DRCI).to receive(:stow_item?).with('#50').and_return(true)
      expect(smelter.send(:keep_piece, '50', 30)).to eq(id: '50', vol: 30, cuttable: true)
    end

    it 'stows when the game will not lower it' do
      allow(DRCI).to receive(:lower_item?).with('#50').and_return(false)
      allow(DRCI).to receive(:stow_item?).with('#50').and_return(true)
      expect(smelter.send(:keep_piece, '50', 30)).to eq(id: '50', vol: 30, cuttable: true)
      expect(smelter.instance_variable_get(:@at_feet)).to be_empty
    end

    it 'never lowers anything outside the private forge (a society crucible room is public)' do
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 8775))
      expect(DRCI).not_to receive(:lower_item?)
      allow(DRCI).to receive(:stow_item?).with('#50').and_return(true)
      expect(smelter.send(:keep_piece, '50', 30)).to eq(id: '50', vol: 30, cuttable: true)
    end

    it 'never lowers anything when the run found no private forge crucible, even in an unmapped room' do
      smelter.instance_variable_set(:@forge_room, nil)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: nil))
      expect(DRCI).not_to receive(:lower_item?)
      allow(DRCI).to receive(:stow_item?).with('#50').and_return(true)
      smelter.send(:keep_piece, '50', 30)
    end

    it 'forgets an ingot at the feet once it is picked up for a crucible' do
      smelter.instance_variable_set(:@at_feet, { '50' => 40 })
      allow(DRCI).to receive(:get_item?).with('#50').and_return(true)
      expect(smelter.send(:pack_to_hand, { id: '50', vol: 40 })).to eq('50')
      expect(smelter.instance_variable_get(:@at_feet)).to be_empty
    end

    it 'forgets an ingot at the feet once deed_carry deeds it, so finish does not list it' do
      smelter.instance_variable_set(:@at_feet, { '50' => 40, '51' => 20 })
      allow(smelter).to receive(:put_away_packet)
      allow(smelter).to receive(:deed_ingot)
      allow(DRCI).to receive(:get_item?).with('#50').and_return(true)
      smelter.send(:deed_carry, '50', 40)
      expect(smelter.instance_variable_get(:@at_feet)).to eq('51' => 20)
    end

    it 'names the ingots left at the feet when the run stops' do
      smelter.instance_variable_set(:@at_feet, { '50' => 40 })
      expect { smelter.send(:finish, 'Stopping.') }.to raise_error(SystemExit)
      expect(displayed_messages).to include(a_string_starting_with('Undeeded ingot(s) at your feet: #50 (40 volumes).'))
    end
  end

  describe 'lifting a tapped ingot with ingots already at the feet' do
    let(:smelter) { SmeltDeeds.new(%w[platinum pack]) }
    let(:deed) { item.new(id: '77', noun: 'deed', name: 'a ingot platinum deed') }
    let(:ours) { obj.new(id: '50', noun: 'ingot', name: 'platinum ingot') }
    let(:tapped) { obj.new(id: '88', noun: 'ingot', name: 'platinum ingot') }

    before do
      smelter.instance_variable_set(:@at_feet, { '50' => 30 })
      allow(smelter).to receive(:waitrt?)
      allow(DRC).to receive(:fix_standing)
      allow(DRCI).to receive(:lift?).with('ingot').and_return(true)
    end

    it 'lowers one of its own ingots again when LIFT takes it, and lifts again' do
      allow(smelter).to receive(:wait_for_held).and_return(ours, tapped)
      expect(DRCI).to receive(:lower_item?).with('#50').once.and_return(true)
      expect(smelter.send(:lift_tapped, deed, 'ingot')).to eq(tapped)
      expect(smelter.instance_variable_get(:@at_feet)).to eq('50' => 30)
    end

    it 'lifts once when nothing of its own is at the feet' do
      smelter.instance_variable_set(:@at_feet, {})
      allow(smelter).to receive(:wait_for_held).and_return(tapped)
      expect(DRCI).to receive(:lift?).once
      expect(DRCI).not_to receive(:lower_item?)
      expect(smelter.send(:lift_tapped, deed, 'ingot')).to eq(tapped)
    end

    it 'stops, with its own ingots still at the feet, when LIFT keeps taking them' do
      allow(smelter).to receive(:wait_for_held).and_return(ours)
      expect(DRCI).to receive(:lower_item?).with('#50').twice.and_return(true)
      expect { smelter.send(:lift_tapped, deed, 'ingot') }.to raise_error(SystemExit)
      expect(displayed_messages).to include(a_string_including('LIFT kept picking up ingots already at your feet'),
                                            a_string_starting_with('Undeeded ingot(s) at your feet: #50 (30 volumes).'))
    end

    it 'stops, naming it in hand, when its own ingot will not go back down' do
      allow(smelter).to receive(:wait_for_held).and_return(ours)
      allow(DRCI).to receive(:lower_item?).and_return(false)
      expect { smelter.send(:lift_tapped, deed, 'ingot') }.to raise_error(SystemExit)
      expect(displayed_messages).to include('Could not lower #50 again; it is in your hands. Stopping.')
      # In hand, so not also sent to the feet for it.
      expect(displayed_messages).not_to include(a_string_including('at your feet: #50'))
    end
  end

  describe 'the deed packet with ingots at the feet' do
    let(:smelter) { SmeltDeeds.new(%w[platinum pack]) }

    it 'gets a packet carried once, before anything goes to the feet' do
      allow(Flags).to receive(:add)
      expect(smelter).to receive(:hold_packet).once
      expect(smelter).to receive(:put_away_packet).once
      2.times { smelter.send(:carry_packet) }
    end

    # The packet's last form used on one metal: the next metal has ingots to
    # lower, so it must find (or buy) a packet before they go down.
    it 'makes sure of a packet again for the next metal, forgetting the one the metal before used up' do
      smelter.instance_variable_set(:@items, [])
      smelter.instance_variable_set(:@by_id, {})
      smelter.instance_variable_set(:@packet_id, '60')
      allow(smelter).to receive(:metals).and_return(%w[platinum damite])
      allow(smelter).to receive(:put_away_packet)
      held_for = []
      allow(smelter).to receive(:hold_packet) { held_for << smelter.instance_variable_get(:@packet_id) }
      metals_run = 0
      allow(smelter).to receive(:smelt_pack) do
        smelter.send(:carry_packet)
        Flags[SmeltDeeds::PACKET_FLAG] = true if (metals_run += 1) == 1
        smelter.send(:stop_packet_watch)
      end
      %w[platinum damite].each { |metal| smelter.send(:run_material, metal) }
      expect(held_for).to eq(['60', nil])
    end

    it 'forgets a packet used up on a metal that ended without stopping the watch' do
      smelter.instance_variable_set(:@packet_id, '60')
      Flags.add(SmeltDeeds::PACKET_FLAG, SmeltDeeds::PACKET_OUT)
      Flags[SmeltDeeds::PACKET_FLAG] = true
      allow(smelter).to receive(:put_away_packet)
      expect(smelter).to receive(:hold_packet) { expect(smelter.instance_variable_get(:@packet_id)).to be_nil }
      smelter.send(:carry_packet)
    end

    it 'does not leave the forge to order a packet while ingots wait at the feet' do
      smelter.instance_variable_set(:@at_feet, { '50' => 30 })
      expect(DRCT).not_to receive(:order_item)
      expect { smelter.send(:order_packet) }.to raise_error(SystemExit)
      expect(displayed_messages).to include(a_string_starting_with('No deed packet left, and ingots wait at your feet'))
    end

    it 'carries a packet before refining and before packing' do
      smelter = SmeltDeeds.new(%w[platinum pack refine])
      pieces = [{ deed: :a, vol: 100, quality: 89 }]
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, pack_pieces: pieces)
      %i[check_tools forge_preflight].each { |m| allow(smelter).to receive(m) }
      allow(DRCI).to receive(:stow_hands).and_return(true)
      expect(smelter).to receive(:carry_packet).ordered
      expect(smelter).to receive(:refine_groups).ordered.and_throw(:stop)
      catch(:stop) { smelter.send(:smelt_pack, []) }
    end

    it 'carries a packet before a plain pack loads a crucible' do
      smelter = SmeltDeeds.new(%w[platinum pack])
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, pack_pieces: [{ deed: :a, vol: 100 }, { deed: :b, vol: 90 }])
      %i[check_tools forge_preflight].each { |m| allow(smelter).to receive(m) }
      allow(DRCI).to receive(:stow_hands).and_return(true)
      expect(smelter).to receive(:carry_packet).ordered
      expect(smelter).to receive(:reach_crucible).ordered.and_throw(:stop)
      catch(:stop) { smelter.send(:smelt_pack, []) }
    end
  end

  describe '#deed_ingot' do
    it 'returns the id of the deed it made' do
      smelter = SmeltDeeds.new(%w[platinum pack])
      smelter.instance_variable_set(:@counts, Hash.new(0))
      ingot = obj.new(id: '900', noun: 'ingot', name: 'platinum ingot')
      allow(smelter).to receive(:held_items).and_return([ingot])
      %i[hold_packet put_back].each { |m| allow(smelter).to receive(m) }
      allow(DRC).to receive(:bput).and_return('You push the ingot to the side and tear off a claim notice from your packet.  After affixing the form ' \
                                                     'securely to the ingot, you record it on a deed for your records.')
      allow(smelter).to receive(:wait_for_held).with(noun: 'deed').and_return(obj.new(id: 555, noun: 'deed', name: 'a deed'))
      expect(smelter.send(:deed_ingot)).to eq('555')
    end
  end

  describe 'pack refine without the ingot cutter' do
    it 'stops before refining anything' do
      smelter = SmeltDeeds.new(%w[platinum pack refine])
      pieces = [{ deed: :a, vol: 100, quality: 89 }]
      allow(smelter).to receive_messages(reach_crucible: '#1', cutter_here?: false)
      allow(smelter).to receive(:ensure_flux)
      expect(smelter).not_to receive(:pack_to_hand)
      expect(DRC).not_to receive(:wait_for_script_to_complete)
      expect { smelter.send(:refine_groups, SmeltDeeds.refine_plan(pieces), pieces, OpenStruct.new) }.to raise_error(SystemExit)
      expect(displayed_messages).to include(a_string_starting_with('pack needs the ingot cutter'))
    end
  end

  describe 'refine_groups checks every refined ingot' do
    it 'sends each refined ingot through refine_to_top before keeping it' do
      smelter = SmeltDeeds.new(%w[haralun pack refine])
      ingot = obj.new(id: '900', noun: 'ingot', name: 'haralun ingot')
      better = obj.new(id: '901', noun: 'ingot', name: 'haralun ingot')
      pieces = [{ deed: :a, vol: 210, quality: 61 }]
      allow(smelter).to receive_messages(reach_crucible: '#1', cutter_here?: true, pack_to_hand: '5', put_in_crucible: true, smelt_crucible: ingot)
      %i[ensure_flux put_away_packet].each { |m| allow(smelter).to receive(m) }
      expect(smelter).to receive(:refine_to_top).with(ingot, '#1').and_return(better)
      allow(smelter).to receive(:count_ingot).with('901').and_return(160)
      allow(smelter).to receive(:keep_piece).with('901', 160, quality: 99).and_return({ id: '901', vol: 160 })
      smelter.send(:refine_groups, SmeltDeeds.refine_plan(pieces), pieces, OpenStruct.new)
      expect(pieces).to eq([{ id: '901', vol: 160 }])
    end
  end

  describe '.analyze_tier' do
    it 'reads the quality tier and the top tier from an ANALYZE of a refined ingot' do
      top = ['You analyze every minute detail of the platinum ingot and smile knowingly to yourself (6/6).',
             'This appears to be a type of refined metal ingot that is masterfully-crafted (13/13).',
             'The ingot is a very easy piece to make (2/12).']
      expect(SmeltDeeds.analyze_tier(top)).to eq([13, 13])
      expect(SmeltDeeds.analyze_tier(['This appears to be a type of refined metal ingot that is of outstanding quality (12/13).'])).to eq([12, 13])
      expect(SmeltDeeds.analyze_tier(['You analyze every minute detail of the platinum ingot and smile knowingly to yourself (6/6).'])).to be_nil
    end

    # Every form of the line in the logs since 2026-06 (lq, 152 lines).
    it 'reads every tier line the game has sent' do
      {
        'masterfully-crafted (13/13)' => [13, 13], 'of outstanding quality (12/13)' => [12, 13],
        'of exceptional quality (11/13)' => [11, 13], 'of superior quality (10/13)' => [10, 13],
        'finely-crafted (9/13)' => [9, 13], 'well-crafted (8/13)' => [8, 13], 'about average in quality (6/13)' => [6, 13]
      }.each do |grade, tier|
        expect(SmeltDeeds.analyze_tier(["This appears to be a type of refined metal ingot that is #{grade}."])).to eq(tier)
      end
    end

    it 'takes the game\'s line, not a player quoting one just before it' do
      lines = ['Bob says, "This appears to be a type of refined metal ingot that is masterfully-crafted (13/13)."',
               'You analyze every minute detail of the platinum ingot and smile knowingly to yourself (6/6).',
               'This appears to be a type of refined metal ingot that is of outstanding quality (12/13).']
      expect(SmeltDeeds.analyze_tier(lines)).to eq([12, 13])
    end
  end

  describe '#refine_to_top' do
    let(:smelter) { SmeltDeeds.new(%w[haralun pack refine]) }
    let(:ingot) { obj.new(id: '900', noun: 'ingot', name: 'haralun ingot') }
    let(:tier12) { ['This appears to be a type of refined metal ingot that is of outstanding quality (12/13).'] }
    let(:tier13) { ['This appears to be a type of refined metal ingot that is masterfully-crafted (13/13).'] }

    it 'refines again while ANALYZE shows it under the top tier (a Q61 ingot came out Q95, 12/13)' do
      second = obj.new(id: '901', noun: 'ingot', name: 'haralun ingot')
      allow(smelter).to receive(:analyze_ingot).and_return(tier12, tier13)
      expect(smelter).to receive(:put_in_crucible).with('900', '#1', 0).and_return(true)
      expect(smelter).to receive(:smelt_crucible).with(refine: true).once.and_return(second)
      expect(smelter.send(:refine_to_top, ingot, '#1')).to eq(second)
    end

    it 'adds no pass to an ingot already in the top tier' do
      allow(smelter).to receive(:analyze_ingot).and_return(tier13)
      expect(smelter).not_to receive(:smelt_crucible)
      expect(smelter.send(:refine_to_top, ingot, '#1')).to eq(ingot)
    end

    it 'stops after the most passes allowed still under the top tier' do
      allow(smelter).to receive(:analyze_ingot).and_return(tier12)
      allow(smelter).to receive(:put_in_crucible).and_return(true)
      allow(smelter).to receive(:smelt_crucible).and_return(ingot)
      expect { smelter.send(:refine_to_top, ingot, '#1') }.to raise_error(SystemExit)
      expect(smelter).to have_received(:smelt_crucible).exactly(3).times
    end

    it 'stops when ANALYZE gives no tier' do
      allow(smelter).to receive(:analyze_ingot).and_return(['You analyze every minute detail of the platinum ingot and smile knowingly to yourself (6/6).'])
      expect(smelter).not_to receive(:smelt_crucible)
      expect { smelter.send(:refine_to_top, ingot, '#1') }.to raise_error(SystemExit)
    end

    it 'stops when the ingot will not go back in the crucible' do
      allow(smelter).to receive(:analyze_ingot).and_return(tier12)
      allow(smelter).to receive(:put_in_crucible).and_return(false)
      expect(smelter).not_to receive(:smelt_crucible)
      expect { smelter.send(:refine_to_top, ingot, '#1') }.to raise_error(SystemExit)
    end
  end

  describe '#analyze_ingot' do
    it 'returns the ANALYZE lines without their XML' do
      smelter = SmeltDeeds.new(%w[haralun pack refine])
      allow(Lich::Util).to receive(:issue_command).with('analyze #900', any_args)
                                                  .and_return(['<pushBold/>This appears to be a type of refined metal ingot that is masterfully-crafted (13/13).<popBold/> '])
      allow(smelter).to receive(:waitrt?)
      expect(smelter.send(:analyze_ingot, '900')).to eq(['This appears to be a type of refined metal ingot that is masterfully-crafted (13/13).'])
    end
  end

  describe 'pack refine dry' do
    it 'shows the refine crucibles and stops before tapping or refining anything' do
      smelter = SmeltDeeds.new(%w[platinum pack refine dry])
      pieces = [{ deed: :a, vol: 210, quality: 87 }, { deed: :b, vol: 88, quality: 99 }]
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, pack_pieces: pieces)
      allow(smelter).to receive(:check_tools)
      allow(DRCI).to receive(:stow_hands).and_return(true)
      expect(smelter).not_to receive(:refine_groups)
      expect(smelter).not_to receive(:pack_to_hand)
      smelter.send(:smelt_pack, [])
      expect(displayed_messages).to include(a_string_matching(/refine: 1 crucible\(s\): 210V Q87/))
      expect(displayed_messages).to include(a_string_matching(/left as they are \(Q99\): 88V/))
    end
  end

  describe 'pack refine with a single piece' do
    let(:smelter) { SmeltDeeds.new(%w[bronze pack refine]) }

    before do
      allow(smelter).to receive_messages(load_settings: OpenStruct.new,
                                         pack_pieces: [{ deed: :a, vol: 50, quality: 70, cuttable: true }])
      allow(smelter).to receive(:check_tools)
      allow(smelter).to receive(:carry_packet)
      allow(smelter).to receive(:put_away_packet)
      allow(DRCI).to receive(:stow_hands).and_return(true)
    end

    it 'deeds the refined ingot instead of leaving it undeeded' do
      refined = { id: '777', vol: 40, cuttable: true, quality: 99 }
      allow(smelter).to receive(:refine_groups) { |_plan, pieces, _s| pieces.replace([refined]) }
      expect(smelter).to receive(:deed_carry).with('777', 40)
      smelter.send(:smelt_pack, [])
    end

    it 'leaves a lone piece that is still a deed alone' do
      allow(smelter).to receive(:refine_groups)
      allow(SmeltDeeds).to receive(:refine_plan).and_return([])
      expect(smelter).not_to receive(:deed_carry)
      smelter.send(:smelt_pack, [])
    end

    # A refined ingot too heavy to stow is deeded in refine_groups (the packet
    # comes out for it); with nothing else to pack the run ends here.
    it 'puts the packet away when the lone piece left is a deed the run made' do
      made = { deed: OpenStruct.new(id: '9001'), vol: 40, cuttable: true, quality: 99 }
      allow(smelter).to receive(:refine_groups) { |_plan, pieces, _s| pieces.replace([made]) }
      expect(smelter).not_to receive(:deed_carry)
      expect(smelter).to receive(:put_away_packet)
      smelter.send(:smelt_pack, [])
      expect(displayed_messages).to include('pack: nothing to do.')
    end
  end

  describe 'tapping a full ingot deed' do
    let(:smelter) { SmeltDeeds.new(%w[platinum pack refine]) }
    let(:deed) { item.new(id: '77', noun: 'deed', name: 'a ingot platinum deed', relation: 'in', parent_id: 'pack') }

    before do
      ingot_inside = item.new(id: '78', noun: 'ingot', name: 'platinum ingot', parent_id: '77')
      smelter.instance_variable_set(:@items, [ingot_inside])
      smelter.instance_variable_set(:@by_id, {})
      smelter.instance_variable_set(:@loose, {})
    end

    it 'skips a full 210 ingot deed in a merge or plain pack' do
      allow(smelter).to receive(:full_ingot?).and_return(true)
      expect(DRC).not_to receive(:bput)
      expect(smelter.send(:tap_held, deed)).to be_nil
    end

    it 'taps it when refining (full_ok), never asking whether it is full' do
      expect(smelter).not_to receive(:full_ingot?)
      allow(DRC).to receive(:bput).with('tap #77', any_args).and_return('You pick up the ingot.')
      allow(smelter).to receive(:wait_for_held).and_return(obj.new(id: '88', noun: 'ingot', name: 'platinum ingot'))
      expect(smelter.send(:tap_held, deed, full_ok: true)).to eq('88')
    end

    it 'passes full_ok from pack_to_hand down to the tap' do
      allow(smelter).to receive(:get_deed)
      expect(smelter).to receive(:tap_held).with(deed, full_ok: true).and_return('88')
      expect(smelter.send(:pack_to_hand, { deed: deed, vol: 210 }, full_ok: true)).to eq('88')
    end

    it 'refine_groups taps with full_ok' do
      ingot = obj.new(id: '900', noun: 'ingot', name: 'platinum ingot')
      pieces = [{ deed: deed, vol: 210, quality: 87 }]
      allow(smelter).to receive_messages(reach_crucible: '#1', cutter_here?: true, put_in_crucible: true, held_items: [ingot], count_ingot: 193)
      %i[ensure_flux put_away_packet ensure_phk].each { |m| allow(smelter).to receive(m) }
      allow(smelter).to receive(:analyze_ingot).and_return(['This appears to be a type of refined metal ingot that is masterfully-crafted (13/13).'])
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRCI).to receive(:stow_item?).and_return(true)
      expect(smelter).to receive(:pack_to_hand).with(pieces.first, full_ok: true).and_return('5')
      smelter.send(:refine_groups, SmeltDeeds.refine_plan(pieces), pieces, OpenStruct.new)
    end
  end

  describe '#ensure_flux' do
    let(:smelter) { SmeltDeeds.new(%w[platinum pack refine]) }
    let(:settings) { OpenStruct.new(crafting_container: 'duffel bag') }

    # No flux in the inventory feed: the flask ;smelt takes is got by name.
    before do
      smelter.instance_variable_set(:@items, [])
      smelter.instance_variable_set(:@by_id, {})
    end

    it 'counts no flux when DRCC finds none, asking it not to stop the script (skip_exit)' do
      expect(DRCC).to receive(:get_crafting_item).with('flux', 'duffel bag', nil, nil, true).and_return(false)
      expect(DRC).not_to receive(:bput)
      expect(smelter.send(:flux_uses, settings)).to eq(0)
    end

    it 'counts the uses of the carried flux and puts it back' do
      allow(DRCC).to receive(:get_crafting_item).and_return(true)
      allow(DRC).to receive(:bput).with('count my flux', any_args).and_return('The borax flux has 47 uses remaining.')
      expect(DRCC).to receive(:stow_crafting_item).with('flux', 'duffel bag', nil)
      expect(smelter.send(:flux_uses, settings)).to eq(47)
    end

    # A flux left in hand would be taken for the next tapped piece and go in the crucible.
    it 'stops when the counted flux could not be put away' do
      flux = obj.new(id: '77', noun: 'flux', name: 'borax flux')
      allow(DRCC).to receive(:get_crafting_item).and_return(true)
      allow(DRC).to receive(:bput).with('count my flux', any_args).and_return('The borax flux has 47 uses remaining.')
      allow(DRCC).to receive(:stow_crafting_item).and_return(false)
      allow(smelter).to receive(:held_items).and_return([flux])
      expect { smelter.send(:flux_uses, settings) }.to raise_error(SystemExit)
      expect(displayed_messages).to include('Could not put the flux (#77) away; it is still in hand. Stopping.')
    end

    before { allow(smelter).to receive(:get_settings).and_return(settings) }

    describe 'with flasks in the inventory feed' do
      let(:bag) { item.new(id: '10', noun: 'bag', name: 'heavy silk duffel bag', relation: 'worn') }
      let(:pack) { item.new(id: '20', noun: 'pack', name: "scuffed traveler's pack", relation: 'worn') }
      let(:flasks) { %w[71 72 73].map { |id| item.new(id: id, noun: 'flux', name: 'borax flux', parent_id: '10') } }

      def feed(smelter, items)
        smelter.instance_variable_set(:@items, items)
        smelter.instance_variable_set(:@by_id, items.to_h { |i| [i.id.to_s, i] })
      end

      before do
        allow(DRCI).to receive(:get_item?).and_return(true)
        allow(smelter).to receive(:put_back)
        allow(smelter).to receive(:held_items).and_return([])
      end

      # The review's case: three full flasks and a plan needing 120 uses buy nothing.
      it 'adds up every carried flask, each got, counted and put back by id' do
        feed(smelter, [bag] + flasks)
        allow(DRC).to receive(:bput).with(/\Acount #7[123]\z/, any_args).and_return('The borax flux has 50 uses remaining.')
        %w[71 72 73].each { |id| expect(smelter).to receive(:put_back).with(id, '10') }
        expect(DRCC).not_to receive(:get_crafting_item)
        expect(DRCT).not_to receive(:order_item)
        smelter.send(:ensure_flux, 'Crossing', 120)
      end

      it 'counts a flask it can no longer get (used up and gone) as none' do
        feed(smelter, [bag] + flasks)
        allow(DRCI).to receive(:get_item?).with('#71').and_return(false)
        allow(DRCI).to receive(:get_item?).with('#71', 'in #10').and_return(false)
        allow(DRC).to receive(:bput).with(/\Acount #7[23]\z/, any_args).and_return('The borax flux has 50 uses remaining.')
        expect(DRC).not_to receive(:bput).with('count #71', any_args)
        expect(smelter.send(:flux_uses, settings)).to eq(100)
      end

      it 'counts only the flasks in the crafting container when crafting_items_in_container lists flux' do
        settings.crafting_items_in_container = %w[flux bellows]
        elsewhere = item.new(id: '74', noun: 'flux', name: 'borax flux', parent_id: '20')
        feed(smelter, [bag, pack, flasks[0], elsewhere])
        allow(DRC).to receive(:bput).with('count #71', any_args).and_return('The borax flux has 50 uses remaining.')
        expect(DRCI).not_to receive(:get_item?).with('#74')
        expect(smelter.send(:flux_uses, settings)).to eq(50)
      end

      it 'counts a flask bought for an earlier metal by id, though the feed read at the start lacks it' do
        feed(smelter, [bag])
        smelter.instance_variable_set(:@bought_flux, [{ id: '77', name: 'borax flux' }])
        allow(DRC).to receive(:bput).with('count #77', any_args).and_return('The borax flux has 46 uses remaining.')
        expect(DRCC).to receive(:stow_crafting_item).with('borax flux', 'duffel bag', nil).and_return(true)
        expect(smelter.send(:flux_uses, settings)).to eq(46)
      end

      it 'stops when a counted flask could not be put back' do
        feed(smelter, [bag, flasks[0]])
        allow(DRC).to receive(:bput).with('count #71', any_args).and_return('The borax flux has 50 uses remaining.')
        allow(smelter).to receive(:held_items).and_return([obj.new(id: '71', noun: 'flux', name: 'borax flux')])
        expect { smelter.send(:flux_uses, settings) }.to raise_error(SystemExit)
        expect(displayed_messages).to include('Could not put the flux (#71) away; it is still in hand. Stopping.')
      end

      # ;smelt unties belt flux first, and a tied item can't be got by id.
      it 'gets the flask by name, as ;smelt does, when the forging belt holds flux' do
        settings.forging_belt = { 'name' => 'forging belt', 'items' => ['borax flux', 'tongs'] }
        feed(smelter, [bag] + flasks)
        expect(DRCC).to receive(:get_crafting_item).and_return(true)
        allow(DRC).to receive(:bput).with('count my flux', any_args).and_return('The borax flux has 47 uses remaining.')
        allow(DRCC).to receive(:stow_crafting_item).and_return(true)
        expect(smelter.send(:flux_uses, settings)).to eq(47)
      end
    end

    it 'remembers each flask it buys, for a later metal to count' do
      allow(smelter).to receive(:flux_uses).and_return(1)
      $test_data.crafting = { 'blacksmithing' => { 'Crossing' => { 'finisher-room' => 8775 } } }
      flux = obj.new(id: '77', noun: 'flux', name: 'borax flux')
      allow(DRCT).to receive(:order_item)
      allow(smelter).to receive(:held_items).and_return([flux], [])
      allow(DRC).to receive(:bput).with('count #77', any_args).and_return('The borax flux has 50 uses remaining.')
      allow(DRCC).to receive(:stow_crafting_item).and_return(true)
      smelter.send(:ensure_flux, 'Crossing', 2)
      expect(smelter.instance_variable_get(:@bought_flux)).to eq([{ id: '77', name: 'borax flux' }])
    end

    it 'buys nothing while the flux has the uses needed' do
      allow(smelter).to receive(:flux_uses).and_return(2)
      expect(DRCT).not_to receive(:order_item)
      smelter.send(:ensure_flux, 'Crossing', 2)
    end

    it 'orders borax flux at the finisher-room when too few uses are left' do
      allow(smelter).to receive(:flux_uses).and_return(1)
      $test_data.crafting = { 'blacksmithing' => { 'Crossing' => { 'finisher-room' => 8775 } } }
      flux = obj.new(id: '77', noun: 'flux', name: 'borax flux')
      expect(DRCT).to receive(:order_item).with(8775, 9)
      # In hand once bought; gone once stowed.
      allow(smelter).to receive(:held_items).and_return([flux], [])
      # DR-Cithrin/2026/12/2026-12-04_10-04-56.xml:10638, a flask just bought.
      allow(DRC).to receive(:bput).with('count #77', any_args).and_return('The borax flux has 50 uses remaining.')
      expect(DRCC).to receive(:stow_crafting_item).with('borax flux', 'duffel bag', nil).and_return(true)
      smelter.send(:ensure_flux, 'Crossing', 2)
    end

    it 'stops when the flux just bought could not be put away' do
      allow(smelter).to receive(:flux_uses).and_return(1)
      $test_data.crafting = { 'blacksmithing' => { 'Crossing' => { 'finisher-room' => 8775 } } }
      flux = obj.new(id: '77', noun: 'flux', name: 'borax flux')
      allow(DRCT).to receive(:order_item)
      allow(smelter).to receive(:held_items).and_return([flux])
      allow(DRC).to receive(:bput).with('count #77', any_args).and_return('The borax flux has 50 uses remaining.')
      allow(DRCC).to receive(:stow_crafting_item).and_return(false)
      allow(DRCI).to receive(:stow_item?).and_return(false)
      expect { smelter.send(:ensure_flux, 'Crossing', 2) }.to raise_error(SystemExit)
      expect(displayed_messages).to include('Could not put the flux (#77) away; it is still in hand. Stopping.')
    end

    # The review's case: one crucible, two uses left, an ingot that needs a third pass.
    it 'orders flux for one crucible when the carried flux has two uses left' do
      allow(smelter).to receive(:flux_uses).and_return(2)
      $test_data.crafting = { 'blacksmithing' => { 'Crossing' => { 'finisher-room' => 8775 } } }
      flux = obj.new(id: '77', noun: 'flux', name: 'borax flux')
      allow(smelter).to receive(:held_items).and_return([flux], [])
      allow(DRC).to receive(:bput).with('count #77', any_args).and_return('The borax flux has 50 uses remaining.')
      allow(DRCC).to receive(:stow_crafting_item).and_return(true)
      expect(DRCT).to receive(:order_item).with(8775, 9).once
      smelter.send(:ensure_flux, 'Crossing', SmeltDeeds::MAX_REFINE_PASSES)
    end

    it 'orders flasks until their uses cover the plan' do
      allow(smelter).to receive(:flux_uses).and_return(3)
      $test_data.crafting = { 'blacksmithing' => { 'Crossing' => { 'finisher-room' => 8775 } } }
      flasks = %w[77 78 79].map { |id| obj.new(id: id, noun: 'flux', name: 'borax flux') }
      allow(smelter).to receive(:held_items).and_return([flasks[0]], [], [flasks[1]], [], [flasks[2]], [])
      allow(DRC).to receive(:bput).with(/\Acount #7[789]\z/, any_args).and_return('The borax flux has 50 uses remaining.')
      allow(DRCC).to receive(:stow_crafting_item).and_return(true)
      expect(DRCT).to receive(:order_item).with(8775, 9).exactly(3).times
      smelter.send(:ensure_flux, 'Crossing', 30 * SmeltDeeds::MAX_REFINE_PASSES)
    end

    it 'stops, with the new flask stowed, when its COUNT gets no answer' do
      allow(smelter).to receive(:flux_uses).and_return(0)
      $test_data.crafting = { 'blacksmithing' => { 'Crossing' => { 'finisher-room' => 8775 } } }
      flux = obj.new(id: '77', noun: 'flux', name: 'borax flux')
      allow(smelter).to receive(:held_items).and_return([flux], [])
      allow(DRC).to receive(:bput).with('count #77', any_args).and_return('')
      expect(DRCC).to receive(:stow_crafting_item).with('borax flux', 'duffel bag', nil).and_return(true)
      expect(DRCT).to receive(:order_item).once
      expect { smelter.send(:ensure_flux, 'Crossing', 4) }.to raise_error(SystemExit)
      expect(displayed_messages).to include('Could not COUNT the new flux #77. Stopping.')
    end

    it 'stops after a bounded number of orders when the flasks come short' do
      allow(smelter).to receive(:flux_uses).and_return(0)
      $test_data.crafting = { 'blacksmithing' => { 'Crossing' => { 'finisher-room' => 8775 } } }
      flux = obj.new(id: '77', noun: 'flux', name: 'borax flux')
      allow(smelter).to receive(:held_items).and_return(*([[flux], []] * 4))
      allow(DRC).to receive(:bput).with('count #77', any_args).and_return('The borax flux has 20 uses remaining.')
      allow(DRCC).to receive(:stow_crafting_item).and_return(true)
      # 120 uses: ceil(120 / 50) + 1 = 4 orders, 80 uses.
      expect(DRCT).to receive(:order_item).exactly(4).times
      expect { smelter.send(:ensure_flux, 'Crossing', 120) }.to raise_error(SystemExit)
      expect(displayed_messages).to include('Flux has 80 use(s) for 120 refine pass(es) after ordering. Stopping.')
    end

    # ;smelt reads the setup's containers, whatever settings= smelt-deeds runs with.
    it 'counts and stows the flux in the setup\'s containers when refine_groups runs with a settings= profile' do
      profile = OpenStruct.new(crafting_container: 'forging satchel', hometown: 'Crossing')
      pieces = [{ deed: :a, vol: 100, quality: 89 }]
      ingot = obj.new(id: '900', noun: 'ingot', name: 'platinum ingot')
      smelter.instance_variable_set(:@loose, {})
      allow(smelter).to receive_messages(reach_crucible: '#1', cutter_here?: true, pack_to_hand: '5', put_in_crucible: true,
                                         held_items: [ingot], count_ingot: 92)
      %i[put_away_packet ensure_phk].each { |m| allow(smelter).to receive(m) }
      allow(smelter).to receive(:analyze_ingot).and_return(['This appears to be a type of refined metal ingot that is masterfully-crafted (13/13).'])
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRCI).to receive(:stow_item?).and_return(true)
      expect(DRCC).to receive(:get_crafting_item).with('flux', 'duffel bag', nil, nil, true).and_return(true)
      allow(DRC).to receive(:bput).with('count my flux', any_args).and_return('The borax flux has 47 uses remaining.')
      expect(DRCC).to receive(:stow_crafting_item).with('flux', 'duffel bag', nil)
      expect(DRCT).not_to receive(:order_item)
      smelter.send(:refine_groups, SmeltDeeds.refine_plan(pieces), pieces, profile)
    end

    it 'stops when no flux can be had' do
      allow(smelter).to receive(:flux_uses).and_return(0)
      $test_data.crafting = { 'blacksmithing' => {} }
      expect { smelter.send(:ensure_flux, 'Nowhere') }.to raise_error(SystemExit)
    end
  end

  describe '.count_volume' do
    it 'reads the volume COUNT reports' do
      expect(SmeltDeeds.count_volume('About 44 volumes of material make up the silversteel ingot.')).to eq(44)
      expect(SmeltDeeds.count_volume('About 1 volume of material make up the silversteel ingot.')).to eq(1)
      expect(SmeltDeeds.count_volume('What were you referring to?')).to be_nil
    end
  end

  # The pack loop against a simulated forge: taps, cuts, smelts and deeds are
  # faked with volumes only, to prove every deed is 210 but the last, no volume
  # is lost, a crucible never holds more than 210 or 22 pieces, and raw pieces
  # are never cut.
  describe 'pack mode loop' do
    def run_pack(smelter, spec)
      ing_s = Struct.new(:id, :noun, :name, keyword_init: true)
      deed_s = Struct.new(:id, :name, keyword_init: true)
      vols = {}
      raw = {}
      pieces = spec.each_with_index.map do |(v, cuttable), i|
        { deed: deed_s.new(id: "d#{i}", name: 'a deed'), vol: v, cuttable: cuttable }
      end
      crucible = 0
      count = 0
      hand = nil
      deeded = []
      smelts = 0
      seq = 0
      new_id = -> { "i#{seq += 1}" }
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, reach_crucible: '#900', cutter_here?: true,
                                         pack_pieces: pieces)
      %i[check_tools put_away_packet ensure_phk echo carry_packet].each { |m| allow(smelter).to receive(m) }
      allow(smelter).to receive(:pack_to_hand) do |piece|
        if piece[:deed]
          id = new_id.call
          vols[id] = piece[:vol]
          raw[id] = !piece[:cuttable]
          hand = id
        else
          hand = piece[:id]
        end
      end
      allow(smelter).to receive(:cut_ingot) do |id, vol, need|
        raise "cut a raw piece ##{id}" if raw[id]

        rest = new_id.call
        vols[id] = need
        vols[rest] = vol - need
        [id, rest, vol - need]
      end
      allow(smelter).to receive(:put_in_crucible) do |id, _c, _n|
        crucible += vols.fetch(id)
        count += 1
        hand = nil
        true
      end
      allow(DRCI).to receive(:stow_item?) do
        hand = nil
        true
      end
      allow(DRC).to receive(:wait_for_script_to_complete).with('smelt') do
        raise "crucible at #{crucible}" if crucible > 210
        raise "crucible with #{count} pieces" if count > 22
        raise 'over 60 smelts: it does not end' if smelts >= 60

        smelts += 1
        hand = new_id.call
        vols[hand] = crucible
        crucible = 0
        count = 0
      end
      allow(smelter).to receive(:held_items) { hand ? [ing_s.new(id: hand, noun: 'ingot', name: 'ingot')] : [] }
      allow(smelter).to receive(:deed_ingot) do
        deeded << vols.fetch(hand)
        hand = nil
      end
      allow(smelter).to receive(:deed_carry) { |id, _v| deeded << vols.fetch(id) }
      smelter.send(:smelt_pack, [])
      [deeded, smelts]
    end

    let(:smelter) { SmeltDeeds.new(%w[niello pack]) }

    it 'packs niello 163/129/127 + a 5-volume bar into 210, 210, 4 in two smelts, never cutting the bar' do
      out, smelts = run_pack(smelter, [[163, true], [129, true], [127, true], [5, false]])
      expect(out).to eq([210, 210, 4])
      expect(smelts).to eq(2)
    end

    it 'leaves a full 210 deed alone' do
      out, = run_pack(smelter, [[210, true], [200, true], [109, true], [89, true], [5, false]])
      expect(out).to eq([210, 193])
    end

    it 'packs ingots: all 210 but the last, nothing lost, the fewest deeds' do
      spec = [188, 178, 146, 112, 103, 94, 81, 77, 48, 47, 45, 45, 15].map { |v| [v, true] }
      out, smelts = run_pack(smelter, spec)
      expect(out[0..-2]).to all(eq(210))
      expect(out.sum).to eq(1179)
      expect(out.size).to eq(6)
      expect(smelts).to eq(6)
    end

    it 'packs only raw pieces (never cut) through short smelts: still 210s plus one remainder' do
      out, = run_pack(smelter, [[5, false]] * 100)
      expect(out[0..-2]).to all(eq(210))
      expect(out.sum).to eq(500)
      expect(out.size).to eq(3)
    end

    it 'mixes ingots with tiny raw nuggets' do
      out, = run_pack(smelter, [[157, true], [145, true], [1, false], [1, false]])
      expect(out).to eq([210, 94])
    end

    it 'does nothing for a single deed' do
      out, smelts = run_pack(smelter, [[88, true]])
      expect(out).to eq([])
      expect(smelts).to eq(0)
    end

    it 'cuts a 208-volume ingot for a 5-volume bar instead of remelting it' do
      expect(run_pack(smelter, [[208, true], [5, false]])).to eq([[210, 3], 1])
    end

    it 'ends when every raw piece is bigger than the gap a short load leaves' do
      [[[20, false]] * 12, [[25, false]] * 10, [[150, false], [100, false]]].each do |spec|
        out, = run_pack(smelter, spec)
        expect(out[0..-2]).to all(eq(210))
        expect(out.sum).to eq(spec.sum(&:first))
      end
    end

    it 'with dry reads the volumes and smelts nothing' do
      out, smelts = run_pack(SmeltDeeds.new(%w[niello pack dry]), [[163, true], [129, true], [5, false]])
      expect([out, smelts]).to eq([[], 0])
    end

    it 'stops rather than smelt a lone ingot that cannot fill the crucible' do
      allow(smelter).to receive_messages(load_settings: OpenStruct.new, reach_crucible: '#900', cutter_here?: true,
                                         pack_pieces: [{ vol: 100, cuttable: true }, { vol: 90, cuttable: true }])
      %i[check_tools echo carry_packet].each { |m| allow(smelter).to receive(m) }
      allow(smelter).to receive(:pack_load).and_return([100, [{ vol: 100, cuttable: true }]])
      expect(DRC).not_to receive(:wait_for_script_to_complete)
      expect { smelter.send(:smelt_pack, []) }.to raise_error(SystemExit)
    end
  end

  describe 'pack dry from the run entry point' do
    it 'never reaches the pack loop' do
      smelter = SmeltDeeds.new(%w[niello pack dry])
      smelter.instance_variable_set(:@items, [])
      smelter.instance_variable_set(:@by_id, {})
      $test_data.items = OpenStruct.new(metal_types: %w[niello])
      allow(smelter).to receive(:pack_pieces).and_return([{ vol: 100, cuttable: true }, { vol: 90, cuttable: true }])
      expect(smelter).not_to receive(:check_tools)
      expect(DRCI).not_to receive(:stow_hands)
      expect(smelter).not_to receive(:pack_load)
      expect(DRC).not_to receive(:wait_for_script_to_complete)
      smelter.send(:run_material, 'niello')
      expect(displayed_messages).to include('pack: dry, nothing smelted.')
    end
  end

  describe 'round handling' do
    let(:smelter) { SmeltDeeds.new(%w[damite]) }
    let(:pack) { item.new(id: 'pack', noun: 'pack', name: 'a pack', relation: 'worn', parent_id: 'player') }
    let(:empty) { obj.new(id: nil, noun: nil, name: 'Empty') }

    before do
      smelter.instance_variable_set(:@by_id, { 'pack' => pack })
      smelter.instance_variable_set(:@items, [pack])
    end

    it 'stows a piece that does not fit and keeps it for next round' do
      allow(DRC).to receive(:bput).and_return('at once would be dangerous')
      expect(DRCI).to receive(:stow_item?).with('#55').and_return(true)
      expect(smelter.send(:put_in_crucible, '55', '#900', 2)).to be false
      expect(smelter.instance_variable_get(:@leftover)).to eq('55')
    end

    it 'stops when a piece does not fit even an empty crucible' do
      allow(DRC).to receive(:bput).and_return('at once would be dangerous')
      expect(DRCI).not_to receive(:stow_item?)
      expect { smelter.send(:put_in_crucible, '55', '#900', 0) }.to raise_error(SystemExit)
    end

    it 'stops on an unknown put reply' do
      allow(DRC).to receive(:bput).and_return('')
      expect { smelter.send(:put_in_crucible, '55', '#900', 1) }.to raise_error(SystemExit)
    end

    it 'puts the material in the crucible by id' do
      expect(DRC).to receive(:bput).with('put #55 in #900', any_args).and_return('You put your lump in the crucible.')
      expect(smelter.send(:put_in_crucible, '55', '#900', 0)).to be true
    end

    it 'puts the material in a crucible known only by name' do
      expect(DRC).to receive(:bput).with('put #55 in crucible', any_args).and_return('You put your lump in the crucible.')
      expect(smelter.send(:put_in_crucible, '55', 'crucible', 0)).to be true
    end

    it 'puts a deed that is too new back where it came from and skips it' do
      deed = item.new(id: '77', noun: 'deed', name: 'a lump damite deed', relation: 'in', parent_id: 'pack')
      allow(DRCI).to receive(:get_item?).with('#77').and_return(true)
      expect(DRC).to receive(:bput).with('tap #77', any_args).and_return('The worker explains')
      expect(DRC).to receive(:bput).with('put #77 in #pack', any_args).and_return('You put your deed in your pack.')
      expect(smelter.send(:tap_deed, deed)).to be_nil
    end

    it 'returns the id of the material that came into the hand, not the deed' do
      deed = item.new(id: '77', noun: 'deed', name: 'a lump damite deed', relation: 'in', parent_id: 'pack')
      allow(DRCI).to receive(:get_item?).with('#77').and_return(true)
      allow(GameObj).to receive(:right_hand).and_return(obj.new(id: '88', noun: 'lump', name: 'medium damite lump'))
      allow(GameObj).to receive(:left_hand).and_return(empty)
      expect(DRC).to receive(:bput).with('tap #77', any_args).and_return('You pick up a medium damite lump')
      expect(smelter.send(:tap_deed, deed)).to eq('88')
    end

    it 'stops on an unknown tap reply' do
      deed = item.new(id: '77', noun: 'deed', name: 'a lump damite deed', relation: 'in', parent_id: 'pack')
      allow(DRCI).to receive(:get_item?).and_return(true)
      allow(DRC).to receive(:bput).and_return('')
      expect { smelter.send(:tap_deed, deed) }.to raise_error(SystemExit)
    end

    it 'gets an eddy deed it stowed from where it went, not through the portal' do
      eddy = item.new(id: 'eddy', noun: 'eddy', name: 'a swirling eddy', relation: 'worn', parent_id: 'player')
      deed = item.new(id: '77', noun: 'deed', name: 'a lump damite deed', relation: 'in', parent_id: 'eddy')
      smelter.instance_variable_set(:@by_id, { 'eddy' => eddy, '77' => deed })
      expect(DRCI).to receive(:get_item?).with('#77', 'portal').ordered.and_return(true)
      expect(DRCI).to receive(:stow_item?).with('#77').ordered.and_return(true)
      expect(DRCI).to receive(:get_item?).with('#77').ordered.and_return(true)
      smelter.send(:get_deed, deed)
      smelter.send(:put_back, '77', 'eddy')
      smelter.send(:get_deed, deed)
    end

    context 'with two pieces in the crucible' do
      before do
        allow(DRC).to receive(:bput).and_return('You put your lump in the crucible.')
        allow(smelter).to receive(:put_away_packet)
        allow(GameObj).to receive(:left_hand).and_return(empty)
        smelter.send(:put_in_crucible, '55', '#900', 0)
        smelter.send(:put_in_crucible, '56', '#900', 1)
      end

      it 'names them when it stops before the smelt' do
        expect { smelter.send(:finish, 'Stopping.') }.to raise_error(SystemExit)
        expect(displayed_messages).to include(a_string_starting_with('Already in the crucible, not smelted: #55 #56.'))
      end

      it 'still names them when ;smelt returns without an ingot (an early exit)' do
        allow(GameObj).to receive(:right_hand).and_return(empty)
        expect { smelter.send(:smelt_crucible) }.to raise_error(SystemExit)
        expect(displayed_messages).to include('No ingot in hand after smelting. Stopping.',
                                              a_string_starting_with('Already in the crucible, not smelted: #55 #56.'))
      end

      it 'forgets them once the new ingot is in hand, and returns it' do
        ingot = obj.new(id: '70', noun: 'ingot', name: 'damite ingot')
        allow(GameObj).to receive(:right_hand).and_return(ingot)
        expect(smelter.send(:smelt_crucible)).to eq(ingot)
        expect(smelter.instance_variable_get(:@in_crucible)).to be_empty
      end
    end

    it 'never puts a deed into an autolooter: it stows it instead' do
      loot = item.new(id: 'ls', noun: 'lootsack', name: 'a heavy Imperial weave cloth lootsack', relation: 'worn',
                      parent_id: 'player')
      smelter.instance_variable_set(:@by_id, { 'ls' => loot })
      expect(DRC).not_to receive(:bput)
      expect(DRCI).to receive(:stow_item?).with('#77').and_return(true)
      smelter.send(:put_back, '77', 'ls')
    end

    context 'when the tapped ingot rests at the feet' do
      let(:deed) { item.new(id: '77', noun: 'deed', name: 'a ingot haralun deed', relation: 'in', parent_id: 'pack') }
      let(:ingot) { obj.new(id: '88', noun: 'ingot', name: 'haralun ingot') }

      before do
        allow(DRCI).to receive(:get_item?).with('#77').and_return(true)
        allow(DRC).to receive(:bput).with('tap #77', any_args).and_return('The ingot rests safely at your feet.')
      end

      it 'gets it by id when it shows as a new room object' do
        allow(GameObj).to receive(:loot).and_return([], [ingot])
        expect(DRCI).to receive(:get_item?).with('#88').and_return(true)
        expect(DRCI).not_to receive(:lift?)
        allow(GameObj).to receive(:right_hand).and_return(ingot)
        allow(GameObj).to receive(:left_hand).and_return(empty)
        expect(smelter.send(:tap_deed, deed)).to eq('88')
      end

      # A private forge: nothing new in GameObj.loot.
      it 'lifts it when it is not a room object' do
        allow(GameObj).to receive(:loot).and_return([])
        expect(DRCI).to receive(:lift?).with('ingot').and_return(true)
        allow(GameObj).to receive(:right_hand).and_return(empty)
        allow(GameObj).to receive(:left_hand).and_return(ingot)
        expect(smelter.send(:tap_deed, deed)).to eq('88')
      end

      it 'stops when LIFT does not pick it up' do
        allow(GameObj).to receive(:loot).and_return([])
        allow(DRCI).to receive(:lift?).and_return(false)
        expect { smelter.send(:tap_deed, deed) }.to raise_error(SystemExit)
      end

      it 'does not LIFT while another ingot lies here as a room object (it could be taken instead)' do
        other = obj.new(id: '60', noun: 'ingot', name: 'damite ingot')
        allow(GameObj).to receive(:loot).and_return([other])
        expect(DRCI).not_to receive(:lift?)
        expect { smelter.send(:tap_deed, deed) }.to raise_error(SystemExit)
      end

      it 'stops when no ingot is in hand after the lift' do
        allow(GameObj).to receive(:loot).and_return([])
        allow(DRCI).to receive(:lift?).and_return(true)
        allow(GameObj).to receive(:right_hand).and_return(empty)
        allow(GameObj).to receive(:left_hand).and_return(empty)
        expect { smelter.send(:tap_deed, deed) }.to raise_error(SystemExit)
      end
    end

    context 'when cutting an ingot' do
      let(:orig) { obj.new(id: '50', noun: 'ingot', name: 'glaes ingot') }
      let(:offcut) { obj.new(id: '51', noun: 'ingot', name: 'glaes ingot') }

      before do
        allow(DRCI).to receive(:get_item?).with('#50').and_return(true)
        allow(DRC).to receive(:bput).with('turn cutter to 44', any_args)
                                    .and_return('You dial the device to 44 and ready it for cutting.')
        allow(DRC).to receive(:bput).with('push #50 with cutter', any_args).and_return('You push')
      end

      def counts(first, second)
        allow(DRC).to receive(:bput).with('count #50', any_args)
                                    .and_return("About #{first} volumes of material make up the glaes ingot.")
        allow(DRC).to receive(:bput).with('count #51', any_args)
                                    .and_return("About #{second} volumes of material make up the glaes ingot.")
      end

      it 'returns the piece of the asked volume first, by COUNT, and the offcut with its volume' do
        allow(GameObj).to receive(:right_hand).and_return(orig)
        allow(GameObj).to receive(:left_hand).and_return(offcut)
        counts(44, 7)
        expect(smelter.send(:cut_ingot, '50', 51, 44)).to eq(['50', '51', 7])
      end

      it 'trusts the counts over the ids when the new piece is the asked one' do
        allow(GameObj).to receive(:right_hand).and_return(orig)
        allow(GameObj).to receive(:left_hand).and_return(offcut)
        counts(7, 44)
        expect(smelter.send(:cut_ingot, '50', 51, 44)).to eq(['51', '50', 7])
      end

      it 'stops when the pieces do not add up to the ingot it cut' do
        allow(GameObj).to receive(:right_hand).and_return(orig)
        allow(GameObj).to receive(:left_hand).and_return(offcut)
        counts(44, 9)
        expect { smelter.send(:cut_ingot, '50', 51, 44) }.to raise_error(SystemExit)
      end

      it 'stops when the cut does not leave two ingots in hand' do
        allow(GameObj).to receive(:right_hand).and_return(orig)
        allow(GameObj).to receive(:left_hand).and_return(empty)
        expect { smelter.send(:cut_ingot, '50', 51, 44) }.to raise_error(SystemExit)
      end

      it 'stops when the cutter will not turn' do
        allow(GameObj).to receive(:right_hand).and_return(orig)
        allow(GameObj).to receive(:left_hand).and_return(empty)
        allow(DRC).to receive(:bput).with('turn cutter to 44', any_args).and_return('What were you referring to?')
        expect { smelter.send(:cut_ingot, '50', 51, 44) }.to raise_error(SystemExit)
      end
    end
  end

  describe 'packet handling' do
    let(:smelter) { SmeltDeeds.new(%w[damite]) }
    let(:packet) { obj.new(id: '300', noun: 'packet', name: 'packet of deed claim forms') }

    before do
      allow(GameObj).to receive(:right_hand).and_return(obj.new(id: nil, noun: nil, name: 'Empty'))
      allow(GameObj).to receive(:left_hand).and_return(obj.new(id: nil, noun: nil, name: 'Empty'))
    end

    it 'takes the first carried packet' do
      smelter.instance_variable_set(:@spares, %w[300])
      expect(DRCI).to receive(:get_item?).with('#300').and_return(true)
      smelter.send(:hold_packet)
      expect(smelter.instance_variable_get(:@packet_id)).to eq('300')
    end

    it 'orders a large packet at the crafting town deed shop when none is carried' do
      smelter.instance_variable_set(:@spares, [])
      allow(smelter).to receive(:load_settings).and_return(OpenStruct.new)
      allow(SmeltDeeds).to receive(:crafting_town).and_return('Crossing')
      $test_data.crafting = { 'deeds' => { 'Crossing' => { 'room' => 8775, 'large_number' => 15 } } }
      expect(DRCT).to receive(:order_item).with(8775, 15) do
        allow(GameObj).to receive(:right_hand).and_return(packet)
      end
      smelter.send(:hold_packet)
      expect(smelter.instance_variable_get(:@packet_id)).to eq('300')
    end

    it 'stops when the crafting town has no deed shop' do
      smelter.instance_variable_set(:@spares, [])
      allow(smelter).to receive(:load_settings).and_return(OpenStruct.new)
      allow(SmeltDeeds).to receive(:crafting_town).and_return('Nowhere')
      $test_data.crafting = { 'deeds' => {} }
      expect { smelter.send(:hold_packet) }.to raise_error(SystemExit)
    end

    it 'drops the packet in use once the game says it ran out of forms' do
      smelter.instance_variable_set(:@packet_id, '300')
      smelter.instance_variable_set(:@spares, %w[301])
      allow(Flags).to receive(:[]).with('smelt-deeds-packet-out').and_return(true)
      allow(Flags).to receive(:reset)
      expect(DRCI).to receive(:get_item?).with('#301').and_return(true)
      smelter.send(:hold_packet)
      expect(smelter.instance_variable_get(:@packet_id)).to eq('301')
    end
  end

  describe '#load_settings' do
    it 'loads the named settings with settings=, else the setup' do
      SmeltDeeds.new(%w[damite settings=task]).send(:load_settings)
      expect($settings_called_with).to eq(['task'])
      SmeltDeeds.new(%w[damite]).send(:load_settings)
      expect($settings_called_with).to be_nil
    end
  end

  describe '#check_tools' do
    let(:smelter) { SmeltDeeds.new(%w[damite]) }

    before { smelter.instance_variable_set(:@items, []) }

    it 'stops before anything else when a smelting tool is missing' do
      $test_settings = OpenStruct.new(adjustable_tongs: true)
      allow(DRCI).to receive(:exists?) { |tool| tool != 'tongs' }
      expect { smelter.send(:check_tools) }.to raise_error(SystemExit)
    end

    it 'wants a shovel instead of tongs without adjustable_tongs, and passes with every tool' do
      $test_settings = OpenStruct.new(adjustable_tongs: false)
      allow(DRCI).to receive(:exists?) { |tool| %w[rod bellows shovel].include?(tool) }
      expect { smelter.send(:check_tools) }.not_to raise_error
    end

    it 'checks the tools ;smelt will use: the setup, even with settings=' do
      allow(DRCI).to receive(:exists?).and_return(true)
      SmeltDeeds.new(%w[damite settings=task]).tap { |s| s.instance_variable_set(:@items, []) }.send(:check_tools)
      expect($settings_called_with).to be_nil
    end
  end

  describe '#reach_crucible' do
    let(:smelter) { SmeltDeeds.new(%w[damite]) }
    let(:settings) { OpenStruct.new }

    before do
      $test_settings = settings
      $room_loot = [obj.new(id: '900', noun: 'crucible', name: 'crucible')]
      allow(DRC).to receive(:bput).with('look in #900', any_args).and_return('There is nothing in there.')
    end

    it 'goes to an empty society crucible in the crafting town and names it by id' do
      expect(DRCC).to receive(:find_empty_crucible).with('Crossing')
      expect(smelter.send(:reach_crucible, 'Crossing')).to eq('#900')
    end

    it 'uses a society crucible, never trying the private forge, when the town data has no currency for the town' do
      allow(smelter).to receive(:load_settings).and_return(settings)
      allow(DRCC).to receive(:use_private_forge?).with(settings).and_return(true)
      expect(DRCC).not_to receive(:go_to_private_forge)
      expect(DRCC).to receive(:find_empty_crucible).with('Volcano')
      expect(smelter.send(:reach_crucible, 'Volcano')).to eq('#900')
    end

    it 'uses the private forge when use_private_forge is set and it has a crucible' do
      $test_data.town = { 'Crossing' => { 'currency' => 'kronars' } }
      allow(smelter).to receive(:load_settings).and_return(settings)
      allow(DRCC).to receive(:use_private_forge?).with(settings).and_return(true)
      allow(DRCC).to receive(:go_to_private_forge).with('Crossing', settings).and_return(true)
      expect(DRCC).not_to receive(:find_empty_crucible)
      expect(smelter.send(:reach_crucible, 'Crossing')).to eq('#900')
    end

    it 'stays in the private forge it already found, without going to it again' do
      smelter.instance_variable_set(:@forge_room, 16_936)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 16_936))
      expect(DRCC).not_to receive(:go_to_private_forge)
      expect(DRCC).not_to receive(:find_empty_crucible)
      expect(smelter.send(:reach_crucible, 'Crossing')).to eq('#900')
    end

    it 'does not leave the private forge when its crucible is not seen and ingots wait at the feet' do
      smelter.instance_variable_set(:@forge_room, 16_936)
      smelter.instance_variable_set(:@at_feet, { '50' => 30 })
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 16_936))
      $room_loot = []
      expect(DRCC).not_to receive(:find_empty_crucible)
      expect { smelter.send(:reach_crucible, 'Crossing') }.to raise_error(SystemExit)
    end

    it 'does not remember a private forge without a crucible' do
      allow(smelter).to receive(:load_settings).and_return(settings)
      allow(DRCC).to receive(:use_private_forge?).with(settings).and_return(true)
      allow(DRCC).to receive(:go_to_private_forge).with('Crossing', settings).and_return(true)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 16_936))
      $room_loot = []
      allow(DRCC).to receive(:find_empty_crucible) { $room_loot = [obj.new(id: '901', noun: 'crucible', name: 'crucible')] }
      allow(DRC).to receive(:bput).with('look in #901', any_args).and_return('There is nothing in there.')
      expect(smelter.send(:reach_crucible, 'Crossing')).to eq('#901')
      expect(smelter.instance_variable_get(:@forge_room)).to be_nil
    end

    it 'remembers the private forge it found a crucible in' do
      $test_data.town = { 'Crossing' => { 'currency' => 'kronars' } }
      allow(smelter).to receive(:load_settings).and_return(settings)
      allow(DRCC).to receive(:use_private_forge?).with(settings).and_return(true)
      allow(DRCC).to receive(:go_to_private_forge).with('Crossing', settings).and_return(true)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 16_936))
      smelter.send(:reach_crucible, 'Crossing')
      expect(smelter.instance_variable_get(:@forge_room)).to eq(16_936)
    end

    it 'stops before loading when something is left in the crucible' do
      allow(DRCC).to receive(:find_empty_crucible)
      allow(DRC).to receive(:bput).with('look in #900', any_args)
                                  .and_return('In the granite crucible you see a medium glaes fragment.')
      expect { smelter.send(:reach_crucible, 'Crossing') }.to raise_error(SystemExit)
    end
  end
end
