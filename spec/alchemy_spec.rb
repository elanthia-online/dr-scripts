# frozen_string_literal: true

require 'yaml'
require_relative 'spec_helper'

# Load the Alchemy class (the trailing Alchemy.new is not executed;
# load_lic_class extracts only the class body).
load_lic_class('alchemy.lic', 'Alchemy')

RSpec.describe Alchemy do
  let(:ingredients) { YAML.unsafe_load_file(File.expand_path('../data/base-ingredients.yaml', __dir__))['ingredients'] }
  let(:blue_flower) { ingredients.find { |ingredient| ingredient['name'] == 'blue flower' } }
  let(:belradi) { ingredients.find { |ingredient| ingredient['name'] == 'belradi moss' } }

  # The commands sent, in order: bput and fput commands, and the gets and
  # puts made through DRCI.
  let(:sent) { [] }

  # Pieces in each stack, by id, as `count #<id>` reports them.
  let(:stack_sizes) { {} }

  # A worn mining pack (the storage and herb container of the 2026-12-17
  # player log) as GameObj.inv lists it.
  let(:pack) { OpenStruct.new(name: 'mining pack', noun: 'pack', id: '72628683') }

  before do
    $worn_items = [pack]
    allow(DRC).to receive(:message)
    allow(DRCI).to receive(:stow_hands)
    allow(DRCC).to receive(:find_press_grinder_room)
    allow(DRC).to receive(:bput) do |command, *_patterns|
      sent << command
      reply_to(command)
    end
    allow(DRCI).to receive(:get_item?) do |item, container|
      sent << "get #{item} from #{container}"
      hold(item.delete_prefix('#'))
      true
    end
    allow(DRCI).to receive(:put_away_item?) do |item, container|
      sent << "put #{item} in #{container}"
      release(item.delete_prefix('#'))
      true
    end
  end

  # An item as lich-5's inventory feed reports it.
  #
  # @param id [String]
  # @param long [String] the full name, e.g. "some crushed blue flowers"
  # @param contents [Array] what is inside it
  # @return [RSpec::Mocks::Double]
  def feed_item(id, long, contents: [])
    item = double("feed item #{long}", id: id, long: long, name: long, noun: long.split.last)
    allow(item).to receive(:contents).with(:in).and_return(contents)
    item
  end

  # The inventory feed answers with the pack holding these stacks.
  #
  # @param stacks [Hash{String => String}] id => full name
  # @return [void]
  def pack_holds(stacks)
    bag = feed_item(pack.id, 'a mining pack', contents: stacks.map { |id, long| feed_item(id, long) })
    snapshot = double('feed snapshot')
    allow(snapshot).to receive(:[]) { |id| id == pack.id ? bag : nil }
    allow(Lich::Common::Inventory).to receive(:refresh).and_return(snapshot)
  end

  # The inventory feed answers with these containers holding these stacks,
  # each listed by Snapshot#all with its parent, as when the container
  # settings are unset and every carried container is searched.
  #
  # @param bags [Hash{String => Hash{String => String}}] container noun =>
  #   (id => full name); a "bucket" is a trash can
  # @param closed [Array<String>] nouns of the closed containers
  # @return [void]
  def containers_hold(bags, closed: [])
    items = bags.each_with_index.flat_map do |(noun, stacks), index|
      bag = double("feed container #{noun}", id: "9#{index}", noun: noun, container?: true, closed?: closed.include?(noun), in_selector: nil)
      stacks.map do |id, long|
        double("feed item #{long}", id: id, long: long, name: long, noun: long.split.last, relation: 'in', parent_item: bag)
      end
    end
    allow(Lich::Common::Inventory).to receive(:refresh).and_return(double('feed snapshot', all: items))
  end

  # @return [Array<String>] the ids held, right hand first
  def held
    @held ||= []
  end

  def hold(id)
    held << id
    show_hands
  end

  def release(id)
    held.delete(id)
    show_hands
  end

  # Shows the held ids in the GameObj hands.
  def show_hands
    right, left = held
    $right_hand = right && "stack #{right}"
    $left_hand = left && "stack #{left}"
    $hand_item_ids = { right: ["stack #{right}", right], left: ["stack #{left}", left] }
  end

  # Replies to a bput: counts by id, and a combine that merges the stack
  # in hand into the other one.
  def reply_to(command)
    case command
    when /\Acount #(\d+)\z/
      pieces = stack_sizes.fetch(Regexp.last_match(1))
      pieces == 1 ? 'There is only one part left of the crushed blue flowers.' : "You count out #{pieces} pieces of material there."
    when /\Acombine #(\d+) with #(\d+)\z/
      made, partial = Regexp.last_match.captures
      return 'That stack of herbs is too large to add more to.' if stack_sizes[made] + stack_sizes[partial] > Alchemy::FULL_STACK

      stack_sizes[partial] += stack_sizes.delete(made)
      release(made)
      'You combine the stacks of herbs together.'
    when /\Acount my /
      'I could not find what you were referring to.'
    else
      ''
    end
  end

  # An Alchemy set up the way initialize leaves it, with one feed snapshot.
  def alchemy(prep_quantity: 100, herb_quantity_needed: 0, storage: 'mining pack', herb_container: 'mining pack')
    instance = Alchemy.allocate
    instance.instance_variable_set(:@alchemy_herb_storage, storage)
    instance.instance_variable_set(:@herb_container, herb_container)
    instance.instance_variable_set(:@alchemy_prep_quantity, prep_quantity)
    instance.instance_variable_set(:@alchemy_herb_quantity, 25)
    instance.instance_variable_set(:@herb_quantity_needed, herb_quantity_needed)
    instance.instance_variable_set(:@press_location, 'Crossing')
    instance.instance_variable_set(:@snapshot, Lich::Common::Inventory.refresh)
    instance
  end

  describe '#prepare_ingredient' do
    # The grinder hands back a prepared stack with a new id.
    #
    # @param ground [Hash{String => String}] fresh id => id of the prepared
    #   stack it becomes
    def grinder_makes(ground)
      allow_any_instance_of(Alchemy).to receive(:fput) do |_instance, command|
        sent << command
        fresh = command[/\Aput #(\d+) in grinder\z/, 1]
        next unless fresh

        release(fresh)
        stack_sizes[ground.fetch(fresh)] = stack_sizes.delete(fresh)
        hold(ground.fetch(fresh))
      end
      allow_any_instance_of(Alchemy).to receive(:waitrt?)
    end

    # 2026-12-17 player log: the pack held both "some blue flowers" and
    # "some crushed blue flowers"; by name the game reaches only the fresh
    # ones as "blue flower", and `count my first blue flower in my mining
    # pack` found nothing, so nothing was ground. By id and full name, each
    # fresh stack is ground and nothing else is touched.
    it 'grinds each fresh blue flower stack by id and merges it into the crushed stack' do
      pack_holds('11' => 'some blue flowers', '12' => 'some blue flowers', '20' => 'some crushed blue flowers')
      stack_sizes.merge!('11' => 6, '12' => 6, '20' => 30)
      grinder_makes('11' => '41', '12' => '42')

      alchemy.prepare_ingredient(blue_flower)

      expect(sent).to eq([
                           'count #20',
                           'get #11 from #72628683', 'put #11 in grinder', 'get #20 from #72628683',
                           'combine #41 with #20', 'count #20', 'put #20 in #72628683',
                           'get #12 from #72628683', 'put #12 in grinder', 'get #20 from #72628683',
                           'combine #42 with #20', 'count #20', 'put #20 in #72628683'
                         ])
      expect(stack_sizes['20']).to eq(42)
    end

    # Damiza's log (her fix): belradi moss #78882261 went into the grinder
    # and came back as crushed belradi #78882261; the id stayed the same
    # through a glance and two swaps. Before, only an id not held before
    # the put counted as the prepared stack, so alchemy said "nothing came
    # out of the grinder" and stopped.
    it 'takes the prepared stack when the grinder hands it back under the fresh stack id' do
      pack_holds('11' => 'some belradi moss')
      stack_sizes['11'] = 6
      allow_any_instance_of(Alchemy).to receive(:fput) do |_instance, command|
        sent << command
        next unless command == 'put #11 in grinder'

        $right_hand = 'crushed belradi'
        $hand_item_ids = { right: ['crushed belradi', '11'], left: [nil, nil] }
      end
      allow_any_instance_of(Alchemy).to receive(:waitrt?)

      alchemy.prepare_ingredient(belradi)

      expect(DRC).not_to have_received(:message).with(/nothing came out/)
      expect(sent).to eq(['get #11 from #72628683', 'put #11 in grinder', 'count #11', 'put #11 in #72628683'])
    end

    # 2026-12-18 Shard log: the room lists '<a exist="107066"
    # noun="grinder">plant grinder</a>' and '<a exist="107064"
    # noun="press">dry press</a>'.
    context 'with the grinder listed in the room' do
      it 'puts the fresh stack in the grinder by its id' do
        $room_loot = [OpenStruct.new(id: '107066', noun: 'grinder', name: 'plant grinder'), OpenStruct.new(id: '107064', noun: 'press', name: 'dry press')]
        pack_holds('11' => 'some blue flowers')
        stack_sizes['11'] = 6
        allow_any_instance_of(Alchemy).to receive(:fput) do |_instance, command|
          sent << command
          next unless command == 'put #11 in #107066'

          release('11')
          stack_sizes['41'] = stack_sizes.delete('11')
          hold('41')
        end
        allow_any_instance_of(Alchemy).to receive(:waitrt?)

        alchemy.prepare_ingredient(blue_flower)

        expect(sent.first(2)).to eq(['get #11 from #72628683', 'put #11 in #107066'])
      end

      it 'names the grinder when the room lists two' do
        $room_loot = [OpenStruct.new(id: '107066', noun: 'grinder'), OpenStruct.new(id: '107067', noun: 'grinder')]
        expect(alchemy.machine_ref('grinder')).to eq('grinder')
      end

      it 'names the press when the room lists none' do
        $room_loot = [OpenStruct.new(id: '107066', noun: 'grinder')]
        expect(alchemy.machine_ref('press')).to eq('press')
      end
    end

    it 'counts no fresh stack as prepared, so a pack of fresh flowers alone is still ground' do
      pack_holds('11' => 'some blue flowers')
      stack_sizes['11'] = 6
      grinder_makes('11' => '41')

      alchemy.prepare_ingredient(blue_flower)

      expect(sent).to eq(['get #11 from #72628683', 'put #11 in grinder', 'count #41', 'put #41 in #72628683'])
    end

    it 'stops before the grinder when the prepared stacks already reach alchemy_prep_quantity' do
      pack_holds('11' => 'some blue flowers', '20' => 'some crushed blue flowers')
      stack_sizes.merge!('11' => 6, '20' => 75)

      expect { alchemy(prep_quantity: 75).prepare_ingredient(blue_flower) }.to raise_error(SystemExit)
      expect(sent).to eq(['count #20'])
      expect(DRCC).not_to have_received(:find_press_grinder_room)
    end

    it 'puts a crushed stack back and keeps the new one apart when the two would pass 75' do
      pack_holds('11' => 'some blue flowers', '20' => 'some crushed blue flowers')
      stack_sizes.merge!('11' => 6, '20' => 72)
      grinder_makes('11' => '41')

      alchemy.prepare_ingredient(blue_flower)

      expect(sent).to eq(['count #20', 'get #11 from #72628683', 'put #11 in grinder', 'get #20 from #72628683',
                          'combine #41 with #20', 'put #20 in #72628683', 'count #20',
                          'count #41', 'put #41 in #72628683'])
    end

    it 'matches a herb whose prepared name is its output, such as crushed belradi' do
      pack_holds('11' => 'some belradi moss', '20' => 'some crushed belradi')
      stack_sizes.merge!('11' => 6, '20' => 36)
      grinder_makes('11' => '41')

      alchemy.prepare_ingredient(belradi)

      expect(sent.first(3)).to eq(['count #20', 'get #11 from #72628683', 'put #11 in grinder'])
    end

    # Review of #8404 (item 3): a forage and a prepare in one run. The
    # snapshot is taken before the forage, so the foraged stacks' ids are
    # carried over from the hand, not listed again.
    it 'grinds the stacks foraged earlier in the same run, by the ids read off the hand' do
      pack_holds('20' => 'some crushed blue flowers')
      stack_sizes.merge!('20' => 30)
      grinder_makes('51' => '41')
      instance = alchemy
      instance.instance_variable_set(:@foraged, ['51'])
      stack_sizes['51'] = 6

      instance.prepare_ingredient(blue_flower)

      expect(sent.first(3)).to eq(['count #20', 'get #51 from #72628683', 'put #51 in grinder'])
    end

    # Review of #8404 (item 4): the game lists fresh jadice as "some jadice
    # flowers" (room listings), so base-ingredients.yaml names it.
    it 'grinds fresh jadice flowers by their plural full name' do
      jadice = ingredients.find { |ingredient| ingredient['name'] == 'jadice flower' }
      pack_holds('11' => 'some jadice flowers', '20' => 'some dried jadice')
      stack_sizes.merge!('11' => 6, '20' => 30)
      allow_any_instance_of(Alchemy).to receive(:fput) { |_instance, command| sent << command }
      allow_any_instance_of(Alchemy).to receive(:waitrt?)

      alchemy.prepare_ingredient(jadice)

      expect(sent).to include('put #11 in press')
    end

    it 'says so when the container holds the herb by a full name base-ingredients.yaml does not give' do
      unnamed = blue_flower.merge('full_name' => nil)
      pack_holds('11' => 'some blue flowers', '20' => 'some crushed blue flowers')
      stack_sizes.merge!('11' => 6, '20' => 30)

      alchemy.prepare_ingredient(unnamed)

      expect(DRC).to have_received(:message).with(/holds blue flowers, which matches neither blue flower nor crushed blue flowers/)
    end

    it 'reports a stack with the noun of the herb\'s other full name, such as dried jadice flowers' do
      jadice = ingredients.find { |ingredient| ingredient['name'] == 'jadice flower' }
      pack_holds('20' => 'some dried jadice flowers')

      alchemy.prepare_ingredient(jadice)

      expect(DRC).to have_received(:message).with(/holds dried jadice flowers, which matches neither jadice flowers nor dried jadice/).once
    end

    it 'says nothing when the container holds only the herb\'s other form' do
      pack_holds('20' => 'some crushed blue flowers')
      stack_sizes.merge!('20' => 30)

      alchemy.prepare_ingredient(blue_flower)

      expect(DRC).not_to have_received(:message)
    end

    # The by-id count reads DR's one-piece reply ("There is only one part
    # left of ..."), so a one-piece stack counts 1, not 0.
    it 'counts a one-piece stack as 1' do
      pack_holds('20' => 'some crushed blue flowers')
      stack_sizes.merge!('20' => 1)

      expect { alchemy(prep_quantity: 1).prepare_ingredient(blue_flower) }.to raise_error(SystemExit)
    end

    # DRCI.count_stack gives 0 for a reply with no count, such as a stack
    # gone since the snapshot ("I could not find what you were referring
    # to."), so it adds nothing toward alchemy_prep_quantity.
    it 'counts a prepared stack the game no longer finds by its id as 0' do
      pack_holds('11' => 'some blue flowers', '20' => 'some crushed blue flowers')
      stack_sizes.merge!('11' => 6, '20' => 0)
      allow(DRC).to receive(:bput) do |command, *_patterns|
        sent << command
        command == 'count #20' ? 'I could not find' : reply_to(command)
      end
      grinder_makes('11' => '41')

      alchemy(prep_quantity: 1).prepare_ingredient(blue_flower)

      expect(sent.first(2)).to eq(['count #20', 'get #11 from #72628683'])
    end

    # 2026-12-17 player report: both settings nil (base.yaml leaves them
    # blank) and two dozen stacks of fresh blue flowers in the pack. With an
    # unset setting alchemy fell back to the by-name path, whose `count my
    # first blue flower in my ` finds nothing, so nothing was ground.
    context 'with alchemy_herb_storage and herb_container unset' do
      it 'grinds the fresh stacks found in any carried container by id, merging into a crushed stack elsewhere' do
        containers_hold({ 'pack'      => { '11' => 'some blue flowers', '12' => 'some blue flowers' },
                          'haversack' => { '20' => 'some crushed blue flowers' } })
        stack_sizes.merge!('11' => 6, '12' => 6, '20' => 30)
        grinder_makes('11' => '41', '12' => '42')

        alchemy(storage: nil, herb_container: nil).prepare_ingredient(blue_flower)

        expect(sent).to eq([
                             'count #20',
                             'get #11 from ', 'put #11 in grinder', 'get #20 from ',
                             'combine #41 with #20', 'count #20', 'put #20 in ',
                             'get #12 from ', 'put #12 in grinder', 'get #20 from ',
                             'combine #42 with #20', 'count #20', 'put #20 in '
                           ])
        expect(DRC).not_to have_received(:message).with(/found by name/)
      end

      it 'leaves alone stacks in a trash can or a closed container' do
        containers_hold({ 'bucket' => { '11' => 'some blue flowers' }, 'sack' => { '12' => 'some blue flowers' } }, closed: ['sack'])

        alchemy(storage: nil, herb_container: nil).prepare_ingredient(blue_flower)

        expect(sent).to be_empty
        expect(DRCC).not_to have_received(:find_press_grinder_room)
      end

      it 'counts the fresh stacks in any carried container toward a forage, so enough on hand forages nothing' do
        allow(DRSkill).to receive(:getrank).and_return(1000)
        allow(DRCT).to receive(:walk_to)
        containers_hold({ 'pack' => { '11' => 'some blue flowers', '12' => 'some blue flowers' } })
        stack_sizes.merge!('11' => 12, '12' => 13)

        alchemy(storage: nil, herb_container: nil, herb_quantity_needed: 25).forage_ingredient(blue_flower)

        expect(sent).to eq(['count #11', 'count #12'])
        expect(DRCT).not_to have_received(:walk_to)
      end

      # DRCI.reachable_feed_item? (Lich 5.27.0) also leaves out what was
      # thrown away and the player's own trash cans (custom_trash_storage),
      # which alchemy's copy of the rule (DRCI::TRASH_STORAGE only) missed.
      it 'leaves alone a stack recorded as thrown away' do
        allow(DRCI).to receive(:thrown_away?) { |id| id == '11' }
        containers_hold({ 'pack' => { '11' => 'some blue flowers', '12' => 'some blue flowers' } })
        stack_sizes.merge!('11' => 6, '12' => 6)
        grinder_makes('12' => '42')

        alchemy(storage: nil, herb_container: nil).prepare_ingredient(blue_flower)

        expect(sent).to eq(['get #12 from ', 'put #12 in grinder', 'count #42', 'put #42 in '])
      end

      it 'leaves alone a stack in a trash can named in custom_trash_storage' do
        allow(DRCI).to receive(:trash_storage).and_return(DRCI::TRASH_STORAGE + ['crate'])
        containers_hold({ 'crate' => { '11' => 'some blue flowers' }, 'pack' => { '20' => 'some crushed blue flowers' } })
        stack_sizes['20'] = 30

        alchemy(storage: nil, herb_container: nil).prepare_ingredient(blue_flower)

        expect(sent).to eq(['count #20'])
        expect(DRCC).not_to have_received(:find_press_grinder_room)
      end

      it 'counts no thrown-away stack toward a forage' do
        allow(DRSkill).to receive(:getrank).and_return(1000)
        allow(DRCT).to receive(:walk_to)
        allow(DRCI).to receive(:thrown_away?) { |id| id == '12' }
        containers_hold({ 'pack' => { '11' => 'some blue flowers', '12' => 'some blue flowers' } })
        stack_sizes.merge!('11' => 12, '12' => 13)
        instance = alchemy(storage: nil, herb_container: nil, herb_quantity_needed: 12)

        instance.forage_ingredient(blue_flower)

        expect(sent).to eq(['count #11'])
        expect(DRCT).not_to have_received(:walk_to)
      end

      it 'skips a stack whose full name only shares the noun, and says so once for the carried containers' do
        containers_hold({ 'pack' => { '11' => 'some blue flowers', '13' => 'some pale blue flowers' } })
        stack_sizes.merge!('11' => 6, '13' => 6)
        grinder_makes('11' => '41')

        alchemy(storage: nil, herb_container: nil).prepare_ingredient(blue_flower)

        expect(sent).not_to include('get #13 from ')
        expect(sent.first(2)).to eq(['get #11 from ', 'put #11 in grinder'])
        expect(DRC).to have_received(:message).with(/the carried containers hold pale blue flowers, which matches neither/).once
      end

      # Inventory.refresh waits on the feed (about 10 s): the stacks come
      # from the snapshot taken once at the start of the run.
      it 'looks the stacks up in the run\'s one snapshot, never asking the feed again' do
        containers_hold({ 'pack' => { '20' => 'some crushed blue flowers' } })
        stack_sizes['20'] = 30
        instance = alchemy(storage: nil, herb_container: nil)
        snapshot = instance.instance_variable_get(:@snapshot)
        allow(DRCI).to receive(:stacks_named).and_call_original

        instance.prepare_ingredient(blue_flower)

        expect(DRCI).to have_received(:stacks_named).with('blue flowers', snapshot: snapshot)
        expect(DRCI).to have_received(:stacks_named).with('crushed blue flowers', snapshot: snapshot)
        expect(Lich::Common::Inventory).to have_received(:refresh).once
      end

      it 'falls back to finding herbs by name when DRCI.stacks_named gives no listing' do
        containers_hold({ 'pack' => { '11' => 'some blue flowers' } })
        allow(DRCI).to receive(:stacks_named).and_return(nil)
        instance = alchemy(storage: nil, herb_container: nil)
        allow(instance).to receive(:count).and_return(0)

        instance.prepare_ingredient(blue_flower)

        expect(DRC).to have_received(:message).with(/found by name/)
        expect(sent).not_to include('get #11 from ')
      end

      it 'names no container in the by-name counts when the feed does not answer' do
        allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)

        alchemy(storage: nil, herb_container: nil).prepare_ingredient(blue_flower)

        expect(sent).to eq(['count my first crushed flower', 'count my first blue flower'])
      end
    end

    it 'falls back to finding herbs by name when the inventory feed does not answer' do
      allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
      instance = alchemy
      allow(instance).to receive(:count).and_return(0)

      instance.prepare_ingredient(blue_flower)

      expect(DRC).to have_received(:message).with(/found by name/)
    end
  end

  describe '#forage_ingredient' do
    before do
      allow(DRSkill).to receive(:getrank).and_return(1000)
      allow(DRCT).to receive(:walk_to)
    end

    it 'counts only the fresh stacks toward what is on hand, by id' do
      pack_holds('11' => 'some blue flowers', '20' => 'some crushed blue flowers')
      stack_sizes.merge!('11' => 24, '20' => 75)

      alchemy(herb_quantity_needed: 24).forage_ingredient(blue_flower)

      expect(sent).to eq(['count #11'])
      expect(DRCT).not_to have_received(:walk_to)
    end

    it 'puts each foraged stack away by the id it has in hand' do
      pack_holds('20' => 'some crushed blue flowers')
      stack_sizes['20'] = 75
      ids = %w[51 52]
      instance = alchemy(herb_quantity_needed: 6)
      allow(instance).to receive(:forage_once) do
        hold(ids.shift)
        :found
      end

      instance.forage_ingredient(blue_flower)

      expect(sent).to eq(['put #51 in #72628683', 'put #52 in #72628683'])
    end
  end

  # The argument handling: parse_args and get_settings stubbed, so the real
  # initialize runs on an allocated instance.
  describe '#initialize' do
    let(:instance) { Alchemy.allocate }
    let(:definitions) { [] }
    let(:args) { OpenStruct.new(target: 'nemoih', forage: 'forage', herb_quantity_needed: nil) }

    before do
      allow(instance).to receive(:parse_args) do |defs|
        definitions.concat(defs)
        args
      end
      allow(instance).to receive(:get_settings).and_return(OpenStruct.new(hometown: 'Crossing'))
      allow(instance).to receive(:get_data).with('ingredients').and_return(OpenStruct.new(ingredients: ingredients))
      allow(Lich::Common::Inventory).to receive(:refresh).and_return(nil)
      allow(instance).to receive(:forage_ingredient)
      allow(instance).to receive(:prepare_ingredient)
    end

    it 'takes no craft argument: alchemy.lic never crafted, and craft was a silent no-op' do
      instance.send(:initialize)

      expect(definitions.flatten.map { |definition| definition[:name] }).not_to include('craft')
    end

    it 'forages the ingredient the target names part of' do
      instance.send(:initialize)

      expect(instance).to have_received(:forage_ingredient).with(hash_including('name' => 'nemoih root'))
      expect(instance).not_to have_received(:prepare_ingredient)
    end

    it 'stops with a message, not a crash, when no ingredient matches' do
      args.target = 'notaherb'

      expect { instance.send(:initialize) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with("Alchemy: no ingredient matching 'notaherb' in data/base-ingredients.yaml.")
      expect(instance).not_to have_received(:forage_ingredient)
    end

    it 'stops with a message when neither forage nor prepare is given, reading no settings' do
      args.forage = nil

      expect { instance.send(:initialize) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/\AAlchemy: say forage, prepare or both/)
      expect(instance).not_to have_received(:get_settings)
    end
  end

  describe '#find_ingredient' do
    let(:instance) { Alchemy.allocate }

    before do
      allow(instance).to receive(:get_data).with('ingredients').and_return(OpenStruct.new(ingredients: ingredients))
    end

    it 'matches part of a name, ignoring case' do
      expect(instance.find_ingredient('NEMOIH')['name']).to eq('nemoih root')
    end

    it 'matches regexp characters as text instead of raising' do
      expect { instance.find_ingredient('nemoih(') }.not_to raise_error
      expect(instance.find_ingredient('nemoih(')).to be_nil
    end
  end
end
