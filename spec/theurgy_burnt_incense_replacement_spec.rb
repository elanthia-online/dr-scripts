# frozen_string_literal: true

require 'ostruct'

load_lic_class('theurgy.lic', 'TheurgyActions')

# #8663: shopping threw the burnt incense stack away before it walked to the
# shop, so a walk, a purchase or a PUT that failed left the character with no
# incense, though the incense ritual lights a burnt stack. The burnt stack is
# now thrown away only once the first incense bought is in the supply
# container, and the new incense is never combined with it.
#
# Game lines: "There are seven parts left of the burnt incense." (player
# log, 2026-06-02); "You tap some burnt incense inside your traveler's
# pack." (player log, 2026-12-29). Feed names are the 14:53 run's ("some
# burnt incense", "some incense").
RSpec.describe TheurgyActions, 'replacing the burnt incense' do
  let(:actions) do
    described_class.allocate.tap do |a|
      a.instance_variable_set(:@settings, OpenStruct.new(theurgy_supply_levels: {}))
      a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
      a.instance_variable_set(:@communes, [])
      a.instance_variable_set(:@data, {})
      a.instance_variable_set(:@hometown, 'Shard')
    end
  end

  # The worn traveler's pack, as GameObj.inv and the feed list it.
  let(:worn_pack) { OpenStruct.new(id: '70001', noun: 'pack', name: "scuffed traveler's pack") }
  let(:pack) do
    double("feed a scuffed traveler's pack", id: '70001', long: "a scuffed traveler's pack", name: "a scuffed traveler's pack",
                                             noun: 'pack', relation: 'worn', parent_item: nil, container?: true, closed?: false,
                                             opaque?: false, in_selector: nil, worn?: true, held?: false)
  end
  let(:incense_shop) { { 'id' => 13_161, 'price' => 45 } }
  let(:burnt) { feed_item('80001', 'some burnt incense') }
  let(:fresh) { feed_item('80009', 'some incense') }

  # What was sent, in order: the purchases, GETs, PUTs, COMBINEs and the
  # disposal, as [verb, argument].
  let(:events) { [] }

  # An item as the feed lists it in the pack.
  def feed_item(id, long)
    double("feed #{long}", id: id, long: long, name: long, noun: long.split.last, relation: 'in', parent_item: pack,
                           container?: false, closed?: false, opaque?: false, in_selector: nil, worn?: false, held?: false)
  end

  # The startup read lists these items in the pack.
  def feed_shows(*items)
    all = [pack, *items]
    snapshot = double('feed snapshot', all: all, worn: all.select(&:worn?))
    allow(snapshot).to receive(:[]) { |id| all.find { |item| item.id == id.to_s } }
    actions.instance_variable_set(:@snapshot, snapshot)
  end

  # An item comes into a hand, the right one first, as GameObj shows it.
  def hold(name, id)
    hand = $right_hand.nil? ? :right : :left
    hand == :right ? $right_hand = name : $left_hand = name
    $hand_item_ids[hand] = [name, id]
    $hand_nouns[name] = 'incense'
    true
  end

  # The hand holding "#<id>" (or an item of that name) lets it go.
  def let_go(ref)
    %i[right left].each do |hand|
      name, id = $hand_item_ids[hand]
      next unless name && (ref == "##{id}" || ref == name || ref == $hand_nouns[name])

      hand == :right ? $right_hand = nil : $left_hand = nil
      $hand_item_ids.delete(hand)
      return true
    end
    false
  end

  # The ids the hands hold now.
  def held
    $hand_item_ids.values.map(&:last)
  end

  def incense_to_buy(count:, target:)
    actions.instance_variable_set(:@item_info, {
      'incense' => { name: 'incense', shop: incense_shop, stackable: true, parts: 10, count: count, restock: true, target: target }
    })
  end

  def incense
    actions.instance_variable_get(:@item_info)['incense']
  end

  before do
    $worn_items = [worn_pack]
    allow(DRC).to receive(:message)
    allow(actions).to receive(:holy_water?).and_return(true)
    allow(actions).to receive(:safe_walk_to).and_return(true)
    allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
    allow(DRCI).to receive(:count_item_parts).with('#80001').and_return(7)
    allow(DRCI).to receive(:count_item_parts).with('#80009').and_return(18)
    # Each purchase hands over a new stack with the next id.
    next_id = 90_001
    allow(DRCT).to receive(:buy_item) do
      events << [:buy, next_id.to_s]
      hold('some incense', next_id.to_s)
      next_id += 1
    end
    allow(DRCI).to receive(:get_item?) do |ref, *|
      events << [:get, ref]
      case ref
      when '#80001' then hold('some burnt incense', '80001')
      when '#80009' then hold('some incense', '80009')
      when /\A#9000\d\z/ then hold('some incense', ref.delete_prefix('#'))
      else false
      end
    end
    allow(DRCI).to receive(:put_away_item?) do |ref, _container|
      events << [:put, ref]
      let_go(ref)
    end
    allow(DRCI).to receive(:in_hands?) { |ref| ref.start_with?('#') ? held.include?(ref.delete_prefix('#')) : !$hand_item_ids.empty? }
    # The disposal takes the burnt stack out of the hand it is in.
    allow(DRCI).to receive(:dispose_trash) do |_name|
      events << [:dispose, held.dup]
      let_go("##{$hand_item_ids.values.find { |name, _id| name == 'some burnt incense' }&.last}")
    end
    # COMBINE merges the left hand's stack into the right's ("You combine a
    # stick of fragrant incense with a stick of fragrant incense.", player
    # log, 2027-01-01).
    allow(DRC).to receive(:bput).with('combine incense with incense', any_args) do
      events << [:combine, held.dup]
      $left_hand = nil
      $hand_item_ids.delete(:left)
      'You combine a stick of fragrant incense with a stick of fragrant incense.'
    end
  end

  describe 'when the replacement never reaches the pack' do
    before do
      feed_shows(burnt)
      incense_to_buy(count: 7, target: 15)
    end

    it 'leaves the burnt stack in the pack, untouched, when the shop cannot be walked to' do
      allow(actions).to receive(:safe_walk_to).and_return(false)

      actions.buy_supplies

      expect(events).to eq([])
      expect(DRCI).not_to have_received(:dispose_trash)
      expect(incense[:count]).to eq(7)
      expect(DRC).to have_received(:message).with("Theurgy: not buying incense: couldn't walk to its shop (room 13161) in Shard.")
    end

    it 'leaves the burnt stack in the pack when the purchase puts no incense in hand' do
      allow(DRCT).to receive(:buy_item) { events << [:buy, nil] }

      actions.buy_supplies

      expect(events).to eq([[:buy, nil]])
      expect(DRCI).not_to have_received(:dispose_trash)
      expect(incense[:count]).to eq(7)
      expect(DRC).to have_received(:message).with(
        "Theurgy: couldn't buy incense at its shop (room 13161) in Shard: no incense came to hand; not buying more incense."
      )
    end

    it 'leaves the burnt stack in the pack when the incense bought cannot be put in it' do
      allow(DRCI).to receive(:put_away_item?) do |ref, _container|
        events << [:put, ref]
        false
      end

      actions.buy_supplies

      expect(events).to eq([[:buy, '90001'], [:put, '#90001']])
      expect(DRCI).not_to have_received(:dispose_trash)
      expect(incense[:count]).to eq(7)
    end

    it 'leaves the burnt stack in the pack when both hands are full, so nothing is bought' do
      $right_hand = 'steel sword'
      $left_hand = 'wooden shield'

      actions.buy_supplies

      expect(events).to eq([])
      expect(DRCI).not_to have_received(:dispose_trash)
    end
  end

  describe 'a replacement that reaches the pack' do
    # Seven burnt parts and nothing else: the copper and the purchases
    # both count none left, so two stacks of ten bring it to 20.
    it 'puts the first stack bought away, then throws the burnt stack away with the hand it freed, and counts only what was bought' do
      feed_shows(burnt)
      incense_to_buy(count: 7, target: 15)

      actions.buy_supplies

      expect(events).to eq(
        [[:buy, '90001'], [:put, '#90001'],
         [:get, '#80001'], [:dispose, ['80001']],
         [:buy, '90002'], [:get, '#90001'], [:combine, %w[90002 90001]], [:put, '#90002']]
      )
      expect(DRCM).to have_received(:ensure_copper_on_hand).with(2 * 45 + 300, anything, 'Shard')
      expect(incense[:count]).to eq(20)
    end

    # The good stack's 18 parts stay, so 12 short of 30 are two stacks.
    it 'combines the first stack bought with the good stack by id, never with the burnt one still in the pack' do
      feed_shows(fresh, burnt)
      incense_to_buy(count: 25, target: 30)

      actions.buy_supplies

      combines = events.select { |verb, _| verb == :combine }.map(&:last)
      expect(combines.first).to eq(%w[90001 80009])
      expect(combines.size).to eq(2)
      expect(combines.flatten).not_to include('80001')
      expect(events).to include([:dispose, ['80001']])
      expect(events.index([:dispose, ['80001']])).to be > events.index([:put, '#90001'])
      expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
      expect(incense[:count]).to eq(38)
    end

    # Before the burnt stack goes, a GET of "incense" by name could take it.
    it 'does not fall back to a GET of incense by name while the burnt stack is still in the pack' do
      feed_shows(fresh, burnt)
      incense_to_buy(count: 25, target: 30)
      allow(DRCI).to receive(:get_item?).with('#80009') do
        events << [:get, '#80009']
        false
      end

      actions.buy_supplies

      expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
      expect(events.select { |verb, _| verb == :combine }.flat_map(&:last)).not_to include('80001')
      expect(DRC).to have_received(:message).with(
        "Theurgy: couldn't get the incense in your traveler's pack (theurgy_supply_container) to combine with the incense " \
        'you bought; it goes in as a stack of its own.'
      )
    end

    it 'keeps the burnt stack, puts it back and counts its parts, when it cannot be thrown away after the purchase' do
      feed_shows(burnt)
      incense_to_buy(count: 7, target: 15)
      allow(DRCI).to receive(:dispose_trash) { |_name| events << [:dispose, held.dup] }

      actions.buy_supplies

      expect(events).to include([:put, '#80001'])
      expect(events.select { |verb, _| verb == :combine }.flat_map(&:last)).not_to include('80001')
      expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
      expect(incense[:count]).to eq(27)
      expect(DRC).to have_received(:message).with(
        "Theurgy: couldn't throw away the burnt incense; it goes back in your traveler's pack (theurgy_supply_container)."
      )
    end
  end

  # FEED_SILENT: with no read, a TAP says whether burnt incense is there.
  describe 'with no startup read' do
    before do
      actions.instance_variable_set(:@snapshot, nil)
      allow(DRCI).to receive(:get_item?) do |ref, *|
        events << [:get, ref]
        case ref
        when 'burnt incense' then hold('some burnt incense', '301')
        when 'incense' then hold('some incense', '80009')
        when /\A#9000\d\z/ then hold('some incense', ref.delete_prefix('#'))
        else false
        end
      end
    end

    it 'gets no burnt incense when the walk fails, though the TAP found some' do
      allow(DRCI).to receive(:inside?).with('burnt incense', '#70001').and_return(true)
      allow(actions).to receive(:safe_walk_to).and_return(false)
      incense_to_buy(count: 7, target: 15)

      actions.buy_supplies

      expect(events).to eq([])
      expect(DRCI).not_to have_received(:dispose_trash)
    end

    it 'gets no incense by name before the burnt incense the TAP found is thrown away' do
      allow(DRCI).to receive(:inside?).with('burnt incense', '#70001').and_return(true)
      incense_to_buy(count: 7, target: 15)

      actions.buy_supplies

      expect(events.first(4)).to eq([[:buy, '90001'], [:put, '#90001'], [:get, 'burnt incense'], [:dispose, ['301']]])
      expect(DRCI).not_to have_received(:get_item?).with('incense', anything)
      expect(incense[:count]).to eq(20)
    end

    # The TAP found none, so the count by name is all good incense: 5 short
    # of 10 is one stack, combined with the stack got by name.
    it 'sends no GET for burnt incense, and combines by name, when the TAP finds none' do
      allow(DRCI).to receive(:inside?).with('burnt incense', '#70001').and_return(false)
      incense_to_buy(count: 5, target: 10)

      actions.buy_supplies

      expect(DRCI).not_to have_received(:get_item?).with('burnt incense', anything)
      expect(DRCI).not_to have_received(:dispose_trash)
      expect(DRCT).to have_received(:buy_item).once
      expect(events).to include([:get, 'incense'], [:combine, %w[90001 80009]])
      expect(DRCI).to have_received(:inside?).once
    end
  end
end
