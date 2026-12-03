# frozen_string_literal: true

require 'ostruct'

require_relative 'spec_helper'

load_lic_class('clean-lumber.lic', 'CleanLumber')

# These specs run the real CleanLumber#initialize with the world stubbed: a
# small model of the game answers every command clean-lumber sends, from the
# real replies of Saelia's 17-deed run (2026-12-03) and the real refusal
# lines seen in other logs. DRC.bput replies are matched the way lich-5's
# DRC.bput matches them, and the hands carry the game's ids the way the XML
# hand tags do: the deed (6129901) becomes a branch with a new id (6129902)
# in the LEFT hand, the branch keeps its id through every cut and scrape, and
# the last scrape turns it into lumber with a new id (6156457) in the right
# hand.
RSpec.describe CleanLumber do
  let(:lumber) { CleanLumber.allocate }

  # Raised by the command guard so a script that would loop forever ends the
  # example instead.
  let(:stuck) { Class.new(StandardError) }

  let(:what_line) { 'What were you referring to?' }
  let(:attendant_line) do
    'An attendant arrives, takes your deed and motions to two burly workers.  ' \
      'The workers carefully load a silverwood branch onto a sled and drag it over in front of you.'
  end
  let(:not_a_hall_line) { 'The deed appears to be redeemable only in one of the Crafting Society Halls.' }
  let(:depot_line) { "The worker explains that item should be available in the Society's depot any moment now." }
  let(:raw_only_line) { 'You stop, realizing that should only be used on raw wood.' }
  let(:cut_lines) do
    ['You begin sawing the ends of the branch, removing the jagged edges from where it was chopped down.',
     'The blade vanishes as it cuts deeper into the wood.',
     'Finally you complete sawing through the branch, sending the jagged stub tumbling away.']
  end
  let(:scrape_lines) do
    ['You begin scraping the edge of the drawknife along the branch, peeling off the bark in large strips.',
     "With most of the bark removed you begin focusing on smoothing the wood's surface using the drawknife.",
     'At last your work completes and the branch is ready to be stacked with other lumber.']
  end

  # The world: what each container word holds, what each hand holds
  # ({ name:, noun:, id: }), and how the next tap is answered.
  let(:containers) { { 'rucksack' => [], 'duffel.bag' => [] } }
  let(:hands) { { right: nil, left: nil } }
  let(:tap_answers) { [] }
  let(:steps) { Hash.new(0) }
  let(:next_lumber_ids) { %w[6156457 6163911 6168000 6168001] }
  # The ids COMBINE gives the stacks it makes, in turn (6164713 is real).
  let(:next_stack_ids) { %w[6164713 6164714 6164715] }
  # Stack ids already at 75 pieces: COMBINE with one is refused.
  let(:full_stacks) { [] }
  let(:combine_cap_line) do
    'The resulting stack of lumber would be too large and unwieldy.  ' \
      'Perhaps you could break them apart and combine smaller portions until they reach a maximum thickness of 75 pieces.'
  end
  # Nouns whose GET the game never answers (bput times out on them).
  let(:unanswered_gets) { [] }
  # Nouns whose GET the game answers with 'I could not find what you were
  # referring to.' (lich-5's DRCI lists it with the GET failures).
  let(:could_not_gets) { [] }
  # Hands a swap leaves as they were (the game answered, the hands never changed).
  let(:swaps_that_move_nothing) { [] }
  # For each swap in turn: how many of clean-lumber's sleeps go by before
  # the swapped hands show (nil or missing: they show at once).
  let(:late_swap_sleeps) { [] }
  # For each lumber PUT in turn: how many of clean-lumber's sleeps go by
  # before the emptied hand shows: a hand update can land after the reply
  # line it belongs to.
  let(:late_put_sleeps) { [] }
  let(:pending_sync) { { sleeps: nil } }
  # For each at-your-feet tap in turn: how many of clean-lumber's sleeps go
  # by before the dropped wood shows in the room's objects (nil or missing:
  # it shows at once).
  let(:late_floor_sleeps) { [] }
  let(:pending_floor) { { sleeps: nil, items: [] } }
  # PUT targets the game refuses ('What were you referring to?').
  let(:refused_puts) { [] }
  # Where a PUT leaves the item in the container: :front, as the game does
  # (an item put back goes in front of the others, so the next ordinal
  # reaches one not yet tried), or :back.
  let(:put_place) { { at: :front } }
  # The room's objects as GameObj.loot lists them.
  let(:floor) { [] }
  # For each cut or scrape in turn, by tool: the lines the game sends
  # instead of the real run's (nil or missing: the real run's lines).
  let(:work_overrides) { Hash.new { |hash, key| hash[key] = [] } }
  # Tools DRCC.get_crafting_item can't get (it returns false).
  let(:missing_tools) { [] }
  # Lines another player sends just before the game answers a command, the
  # first time that command is sent.
  let(:speech) { {} }

  # Everything clean-lumber did, in order: each command sent
  # and :pause for each fixed pause.
  let(:events) { [] }
  let(:messages) { [] }

  def sent
    events.grep(String)
  end

  # The messages other than the per-piece progress and the closing summary:
  # every stop, skip and warning.
  def problems
    messages.grep_v(/\Aclean-lumber: (cleaned the .* so far|done\. Cleaned )/)
  end

  def deed(material_noun, id:)
    { name: 'silverwood deed', noun: 'deed', id: id,
      material: { name: "silverwood #{material_noun}", noun: material_noun, id: (id.to_i + 1).to_s } }
  end

  def raw(noun, id:)
    { name: "silverwood #{noun}", noun: noun, id: id }
  end

  def held(name, noun:, id:)
    { name: name, noun: noun, id: id }
  end

  # Put items in hands before the run, e.g. hold(right: held(...)).
  def hold(**items)
    hands.merge!(items)
    sync_hands
  end

  # Publish the hands the way GameObj shows them.
  def sync_hands
    $right_hand = hands[:right]&.fetch(:name)
    $left_hand = hands[:left]&.fetch(:name)
    $hand_item_ids = hands.compact.transform_values { |item| [item[:name], item[:id]] }
    $hand_nouns = hands.values.compact.to_h { |item| [item[:name], item[:noun]] }
  end

  def free_hand(prefer = :right)
    ([prefer] + (%i[right left] - [prefer])).find { |hand| hands[hand].nil? }
  end

  def hand_holding(target)
    id = target.delete_prefix('#') if target.start_with?('#')
    noun = target.delete_prefix('my ')
    %i[right left].find { |hand| hands[hand] && (id ? hands[hand][:id] == id : hands[hand][:noun] == noun) }
  end

  def take_into_hand(item)
    hand = free_hand
    raise stuck, "no free hand for #{item[:name]}" unless hand

    hands[hand] = item
    sync_hands
  end

  # The game's answer to one command, as the lines it sends.
  def game(command)
    case command
    when /\Aget (?:(#{$ORDINALS.join('|')}) )?(\w+) (\w+) from (?:my (\S+)|#(\d+))\z/
      get_from(Regexp.last_match(3), Regexp.last_match(4) || "##{Regexp.last_match(5)}", ordinal: Regexp.last_match(1))
    when /\Aget #(\d+)\z/ then get_from_floor(Regexp.last_match(1))
    when /\Aget #(\d+) from (?:my (\S+)|#(\d+))\z/ then get_by_id(Regexp.last_match(1), Regexp.last_match(2) || "##{Regexp.last_match(3)}")
    when /\Atap (.+)\z/ then tap_deed(Regexp.last_match(1))
    when 'swap' then swap_hands
    when /\Acut (.+) with my saw\z/ then work(Regexp.last_match(1), 'saw', cut_lines, 'Roundtime: 10 sec.')
    when /\Ascrape (.+) with my drawknife\z/ then work(Regexp.last_match(1), 'drawknife', scrape_lines, 'Roundtime: 12 sec.')
    when /\Acombine #(\d+) with #(\d+)\z/ then combine(Regexp.last_match(1), Regexp.last_match(2))
    when /\Aput (.+) in (?:my (\S+)|#(\d+))\z/ then put_in(Regexp.last_match(1), Regexp.last_match(2) || "##{Regexp.last_match(3)}")
    else []
    end
  end

  # The game's GET: 'second silverwood deed' is the second matching item in
  # the bag. A deed's long name names its wood: 'a deed for a silverwood
  # branch' (Saelia 2026-12-03), 'a deed for some mistwood lumber' (18 in
  # the logs).
  def get_from(noun, word, ordinal: nil)
    return [] if unanswered_gets.include?(noun)
    return ['I could not find what you were referring to.'] if could_not_gets.include?(noun)

    bag = containers[word] || []
    matches = bag.each_index.select { |i| bag[i][:noun] == noun }
    index = matches[ordinal ? $ORDINALS.index(ordinal) : 0]
    return [what_line] unless index

    item = bag.delete_at(index)
    take_into_hand(item)
    ["You get #{long_name(item)} from inside your bag."]
  end

  def get_by_id(id, word)
    bag = containers[word] || []
    index = bag.index { |item| item[:id] == id }
    return [what_line] unless index

    item = bag.delete_at(index)
    take_into_hand(item)
    ["You get #{long_name(item)} from inside your bag."]
  end

  def long_name(item)
    return item[:long_name] if item[:long_name]
    return "a #{item[:name]}" unless item[:noun] == 'deed'

    item[:material][:noun] == 'lumber' ? "a deed for some #{item[:material][:name]}" : "a deed for a #{item[:material][:name]}"
  end

  def get_from_floor(id)
    index = floor.index { |obj| obj.id == id }
    return [what_line] unless index

    obj = floor.delete_at(index)
    take_into_hand(held(obj.name, noun: obj.noun, id: obj.id))
    ["You pick up the #{obj.noun}."]
  end

  # Leave item on the floor, as the room's object list shows it.
  def drop_on_floor(item)
    floor << OpenStruct.new(name: item[:name], noun: item[:noun], id: item[:id])
  end

  def tap_deed(target)
    hand = hand_holding(target)
    return ['I could not find what you were referring to.'] unless hand && hands[hand][:noun] == 'deed'

    answer = tap_answers.shift || :hall
    deed = hands[hand]
    case answer
    when :hall
      hands[hand] = nil
      hands[free_hand(:left)] = deed[:material]
      sync_hands
      [attendant_line, "You pick up the #{deed[:material][:noun]}."]
    when :hall_hand_late
      hands[hand] = nil
      sync_hands
      [attendant_line, "You pick up the #{deed[:material][:noun]}."]
    when :not_a_hall then [not_a_hall_line]
    when :depot_keeps_deed then [depot_line]
    when :unknown then ['A reply clean-lumber has never seen.']
    when :depot_takes_deed
      hands[hand] = nil
      sync_hands
      [depot_line]
    when Array # [:feet, line, what lands on the floor: an item or an Array of them (the deed's wood unless given)]
      _, line, item = answer
      hands[hand] = nil
      sync_hands
      items = item.is_a?(Array) ? item : [item || deed[:material]]
      late = late_floor_sleeps.shift
      late ? pending_floor.merge!(sleeps: late, items: items) : items.each { |dropped| drop_on_floor(dropped) }
      [line]
    end
  end

  def swap_hands
    return [] if swaps_that_move_nothing.shift

    hands[:right], hands[:left] = hands[:left], hands[:right]
    late = late_swap_sleeps.shift
    late ? pending_sync[:sleeps] = late : sync_hands
    hands[:right] ? ["You move a #{hands[:right][:name]} to your right hand."] : []
  end

  def work(target, tool, lines, roundtime)
    raise stuck, "#{tool} not held" unless hands.values.compact.any? { |item| item[:noun] == tool }

    hand = hand_holding(target)
    return [raw_only_line] unless hand && %w[stick log branch limb].include?(hands[hand][:noun])

    override = work_overrides[tool].shift
    return override if override

    step = steps[[tool, hands[hand][:id]]]
    steps[[tool, hands[hand][:id]]] += 1
    if tool == 'drawknife' && step >= 2
      hands[hand] = held('silverwood lumber', noun: 'lumber', id: next_lumber_ids.shift)
      sync_hands
    end
    [lines[[step, 2].min], roundtime]
  end

  # The game's COMBINE of two held stacks: a new stack with a new id in the
  # left hand, or the 75-piece refusal when either stack is in full_stacks.
  def combine(first, second)
    held_ids = hands.values.compact.select { |item| item[:noun] == 'lumber' }.map { |item| item[:id] }
    return ['You must be holding both substances to combine them.  For more information, see HELP VERB COMBINE.'] unless ([first, second] - held_ids).empty?
    return [combine_cap_line] if full_stacks.intersect?([first, second])

    hands[:right] = nil
    hands[:left] = held('silverwood lumber', noun: 'lumber', id: next_stack_ids.shift)
    sync_hands
    ['You combine the stacks of lumber together.']
  end

  def put_in(target, word)
    hand = hand_holding(target)
    return [what_line] if refused_puts.delete(target)
    return [what_line] unless hand && containers.key?(word)

    item = hands[hand]
    put_place[:at] == :front ? containers[word].unshift(item) : containers[word].push(item)
    hands[hand] = nil
    late = item[:noun] == 'lumber' ? late_put_sleeps.shift : nil
    late ? pending_sync[:sleeps] = late : sync_hands
    ["You put your #{item[:noun]} in your bag."]
  end

  # lich-5 DRC.bput matching: Strings compile to /x/i, each line is tried
  # against every pattern in order, and the first match's text is returned.
  def model_bput(lines, patterns)
    regexes = patterns.flatten.map { |item| item.is_a?(Regexp) ? item : /#{item}/i }
    lines.each do |line|
      regexes.each do |regex|
        match = line.match(regex)
        return match.to_a.first if match
      end
    end
    ''
  end

  def send_command(command)
    events << command
    raise stuck, "sent #{command.inspect} 30 times" if sent.count(command) > 30

    Array(speech.delete(command)) + game(command)
  end

  before do
    $test_settings = OpenStruct.new(crafting_container: 'duffel bag', crafting_items_in_container: %w[saw],
                                    shaping_belt: nil, engineering_belt: { 'name' => 'odaj', 'items' => ['drawknife'] })
    $parsed_args = OpenStruct.new(type: 'silverwood', source: 'rucksack', storage: 'duffel.bag')
    $room_loot = floor
    sync_hands
    allow(DRC).to receive(:bput) { |command, *patterns| model_bput(send_command(command), patterns) }
    allow(lumber).to receive(:fput) { |command| send_command(command) }
    allow(lumber).to receive(:pause) { events << :pause }
    allow(lumber).to receive(:waitrt?)
    allow(lumber).to receive(:sleep) do
      if pending_floor[:sleeps]
        pending_floor[:sleeps] -= 1
        if pending_floor[:sleeps].zero?
          pending_floor[:sleeps] = nil
          pending_floor[:items].each { |dropped| drop_on_floor(dropped) }
        end
      end
      next unless pending_sync[:sleeps]

      pending_sync[:sleeps] -= 1
      next unless pending_sync[:sleeps].zero?

      pending_sync[:sleeps] = nil
      sync_hands
    end
    allow(DRC).to receive(:message) { |text, *| messages << text }
    allow(DRCC).to receive(:get_crafting_item) do |tool, *|
      next false if missing_tools.include?(tool)

      take_into_hand(held("steel #{tool}", noun: tool, id: tool == 'saw' ? '5642059' : '5641918'))
      true
    end
    allow(DRCC).to receive(:stow_crafting_item) do |tool, *|
      hand = %i[right left].find { |h| hands[h]&.fetch(:noun) == tool }
      hands[hand] = nil if hand
      sync_hands
      true
    end
  end

  def run_clean_lumber
    lumber.send(:initialize)
  end

  let(:misses) do
    %w[stick log branch limb].map { |size| "get silverwood #{size} from my rucksack" }
  end

  describe 'hands at the start (R-03)' do
    it 'stops before any command and names the weapon when the right hand holds one' do
      containers['rucksack'] << deed('branch', id: '6129901')
      hold(right: held('steel broadsword', noun: 'broadsword', id: '700001'))

      run_clean_lumber

      expect(sent).to be_empty
      expect(messages.join).to include('empty your hands first: you are holding steel broadsword. Nothing was moved.')
      expect(containers['rucksack'].map { |item| item[:id] }).to eq(['6129901'])
    end

    it 'stops before any command when the saw is already in the right hand' do
      containers['rucksack'] << deed('branch', id: '6129901')
      hold(right: held('steel serrated wood saw', noun: 'saw', id: '5642059'))

      run_clean_lumber

      expect(sent).to be_empty
      expect(messages.join).to include('steel serrated wood saw')
    end

    it 'stops before any command and names both items when both hands are busy' do
      containers['rucksack'] << raw('log', id: '800001')
      hold(right: held('steel drawknife', noun: 'drawknife', id: '5641918'),
           left: held('silverwood lumber', noun: 'lumber', id: '6156457'))

      run_clean_lumber

      expect(sent).to be_empty
      expect(messages.join).to include('steel drawknife').and include('silverwood lumber')
    end
  end

  describe 'hands before each GET and tap (R-03, D9)' do
    it 'does not get the next deed when the lumber cannot be stored' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')
      containers.delete('duffel.bag') # the storage word names no container, so the stack stays in hand

      run_clean_lumber

      expect(sent.grep(/\Aget silverwood deed/).size).to eq(1)
      expect(sent.grep(/\Atap/)).to eq(['tap #6129901'])
      expect(hands.values.compact.map { |item| item[:id] }).to eq(['6156457'])
      expect(containers['rucksack'].map { |item| item[:id] }).to eq(['6129903'])
      expect(messages.join).to include('could not put the lumber in your duffel.bag (What were you referring to)')
        .and include('the remaining deeds are untouched')
    end

    it 'gets the next deed when the stored stack leaves the hand only after the PUT reply' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')
      late_put_sleeps << 3 << 3

      run_clean_lumber

      expect(sent.grep(/\Atap/)).to eq(['tap #6129901', 'tap #6129903'])
      expect(sent.grep(/\Aget silverwood deed/).size).to eq(3)
      expect(containers['duffel.bag'].map { |item| item[:id] }).to eq(['6164713'])
      expect(problems).to be_empty
    end

    it 'tries no later size once a GET stops the run' do
      containers['rucksack'] << raw('stick', id: '800001') << raw('log', id: '800002') << deed('branch', id: '6129901')
      unanswered_gets << 'stick'

      run_clean_lumber

      expect(sent).to eq(['get silverwood stick from my rucksack'])
      expect(containers['rucksack'].map { |item| item[:id] }).to eq(%w[800001 800002 6129901])
      expect(messages.join).to include("'get silverwood stick from my rucksack' got no reply")
    end

    it 'sends no tap when the deed GET puts nothing new in hand' do
      containers['rucksack'] << deed('branch', id: '6129901')
      unanswered_gets << 'deed'

      run_clean_lumber

      expect(sent.grep(/\Atap/)).to be_empty
      expect(sent.grep(/\Acut|\Ascrape/)).to be_empty
      expect(messages.join).to include('get silverwood deed from my rucksack')
    end
  end

  describe 'the tap reply (R-01)' do
    it 'puts the deed back by id and stops when the room is not a Crafting Society hall' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')
      tap_answers << :not_a_hall

      run_clean_lumber

      expect(sent).to eq(misses + ['get silverwood deed from my rucksack', 'tap #6129901', 'put #6129901 in my rucksack'])
      expect(containers['rucksack'].map { |item| item[:id] }).to contain_exactly('6129901', '6129903')
      expect(messages.join).to include('redeemable only in one of the Crafting Society Halls').and include('back in your rucksack')
    end

    it 'stops and says the deed is still in hand when it cannot be put back' do
      containers['rucksack'] << deed('branch', id: '6129901')
      tap_answers << :not_a_hall
      refused_puts << '#6129901'

      run_clean_lumber

      expect(sent.last(2)).to eq(['tap #6129901', 'put #6129901 in my rucksack'])
      expect(hands.values.compact.map { |item| item[:id] }).to eq(['6129901'])
      expect(messages.join).to include('could not be put back in your rucksack, so it is still in your hands')
    end

    it 'puts the deed back by id and stops when the worker says the wood is not in the depot yet' do
      containers['rucksack'] << deed('branch', id: '6129901')
      tap_answers << :depot_keeps_deed

      run_clean_lumber

      expect(sent.last(2)).to eq(['tap #6129901', 'put #6129901 in my rucksack'])
      expect(hands.values.compact).to be_empty
      expect(messages.join).to include("available in the Society's depot any moment now")
    end

    it 'stops without a put when the worker takes the deed and the wood is not in the depot yet' do
      containers['rucksack'] << deed('branch', id: '6129901')
      tap_answers << :depot_takes_deed

      run_clean_lumber

      expect(sent.last).to eq('tap #6129901')
      expect(messages.join).to include("available in the Society's depot any moment now").and include('no longer in your hands')
    end

    # The real at-your-feet lines are for lumber (Kurtus, Fidon) and ingots
    # (smelt-deeds.lic). Neither is raw wood, so clean-lumber leaves it there.
    { 'The lumber rests safely at your feet.' => %w[lumber 6129902],
      'The ingot rests safely at your feet.'  => %w[ingot 6129902] }.each do |feet_line, (noun, id)|
      it "leaves the #{noun} on the floor and stops on '#{feet_line}'" do
        containers['rucksack'] << deed('branch', id: '6129901')
        tap_answers << [:feet, feet_line, held("silverwood #{noun}", noun: noun, id: id)]

        run_clean_lumber

        expect(sent.last).to eq('tap #6129901')
        expect(floor.map(&:id)).to eq([id])
        expect(messages.join).to include(feet_line.chomp('.')).and include('pick it up and put it away')
      end
    end

    # Modelled on the real lumber line: the regex takes any noun.
    it 'picks the branch up from the floor by its id and saws it when the tap leaves it at your feet' do
      containers['rucksack'] << deed('branch', id: '6129901')
      floor << OpenStruct.new(name: 'silverwood branch', noun: 'branch', id: '9000001') # someone else's, there before the tap
      tap_answers << [:feet, 'The branch rests safely at your feet.']

      run_clean_lumber

      expect(sent).to include('tap #6129901', 'get #6129902', 'cut #6129902 with my saw', 'scrape #6129902 with my drawknife')
      expect(sent).not_to include('get #9000001')
      expect(floor.map(&:id)).to eq(['9000001'])
      expect(containers['duffel.bag'].map { |item| item[:id] }).to eq(['6156457'])
      expect(problems).to be_empty
    end

    it 'waits for the branch to show in the room when the room update lands after the at-your-feet line' do
      containers['rucksack'] << deed('branch', id: '6129901')
      tap_answers << [:feet, 'The branch rests safely at your feet.']
      late_floor_sleeps << 3

      run_clean_lumber

      expect(sent).to include('tap #6129901', 'get #6129902', 'cut #6129902 with my saw')
      expect(containers['duffel.bag'].map { |item| item[:id] }).to eq(['6156457'])
      expect(problems).to be_empty
    end

    it 'picks up nothing and says so when two new raw wood items land at your feet' do
      containers['rucksack'] << deed('branch', id: '6129901')
      tap_answers << [:feet, 'The branch rests safely at your feet.', [raw('branch', id: '6129902'), raw('branch', id: '9000002')]]

      run_clean_lumber

      expect(sent.last).to eq('tap #6129901')
      expect(floor.map(&:id)).to eq(%w[6129902 9000002])
      expect(messages.join).to include('found 2 new raw wood items there and cannot tell which is yours')
      expect(messages.join).not_to include('found no raw wood')
    end

    it 'puts the deed back by id and stops when the tap reply is one clean-lumber does not know' do
      containers['rucksack'] << deed('branch', id: '6129901')
      tap_answers << :unknown

      run_clean_lumber

      expect(sent.last(2)).to eq(['tap #6129901', 'put #6129901 in my rucksack'])
      expect(containers['rucksack'].map { |item| item[:id] }).to eq(['6129901'])
      expect(messages.join).to include("'tap #6129901' got no reply clean-lumber knows").and include('back in your rucksack')
    end

    it 'stops instead of cutting when the pickup reply comes but no new item shows in hand' do
      containers['rucksack'] << deed('branch', id: '6129901')
      tap_answers << :hall_hand_late

      run_clean_lumber

      expect(sent.last).to eq('tap #6129901')
      expect(sent.grep(/\Aswap|\Acut/)).to be_empty
      expect(messages.join).to include("'tap #6129901': the game said you picked up the wood, but no new item showed in your hands within 1 s")
    end
  end

  describe 'working the wood by id (R-11)' do
    it 'taps the deed and saws and scrapes the branch by their ids, as in the real run' do
      containers['rucksack'] << deed('branch', id: '6129901')

      run_clean_lumber

      expect(sent).to eq(misses + [
        'get silverwood deed from my rucksack',
        'tap #6129901',
        'swap',
        'cut #6129902 with my saw', 'cut #6129902 with my saw', 'cut #6129902 with my saw',
        'scrape #6129902 with my drawknife', 'scrape #6129902 with my drawknife', 'scrape #6129902 with my drawknife',
        'get silverwood lumber from my duffel.bag', 'put #6156457 in my duffel.bag',
        'get silverwood deed from my rucksack'
      ])
      expect(containers['duffel.bag'].map { |item| item[:id] }).to eq(['6156457'])
      expect(problems).to be_empty
    end

    it 'combines the second deed into the stack and leaves both hands empty' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')

      run_clean_lumber

      expect(sent).to include('tap #6129903', 'cut #6129904 with my saw', 'scrape #6129904 with my drawknife')
      expect(containers['duffel.bag'].map { |item| item[:id] }).to eq(['6164713'])
      expect(hands.values.compact).to be_empty
    end

    it 'saws raw wood from the source by its id, with no tap and no swap' do
      containers['rucksack'] << raw('log', id: '800001')

      run_clean_lumber

      expect(sent).to include('cut #800001 with my saw', 'scrape #800001 with my drawknife')
      expect(sent.grep(/\Atap|\Aswap/)).to be_empty
      expect(containers['duffel.bag'].map { |item| item[:id] }).to eq(['6156457'])
    end

    it 'stops instead of sawing when the swap leaves the branch out of the right hand' do
      containers['rucksack'] << deed('branch', id: '6129901')
      swaps_that_move_nothing << true

      run_clean_lumber

      expect(sent.last).to eq('swap')
      expect(sent.grep(/\Acut/)).to be_empty
      expect(messages.join).to include('silverwood branch')
    end
  end

  # D1: a lumber deed is never tapped. Its wood is already lumber, which the
  # saw and drawknife cannot work, and a tap would spend the deed. It goes
  # back in the source by its id, in front of the other deeds, so the next
  # GET asks for the second, then the third <type> deed.
  describe 'lumber deeds in the source (R-04)' do
    def lumber_deed(id:)
      deed('lumber', id: id)
    end

    it 'puts the lumber deed back by id, never taps it, and gets the raw deed behind it as the second deed' do
      containers['rucksack'] << lumber_deed(id: '6200001') << deed('branch', id: '6129901')

      run_clean_lumber

      expect(sent).to eq(misses + [
        'get silverwood deed from my rucksack',
        'put #6200001 in my rucksack',
        'get second silverwood deed from my rucksack',
        'tap #6129901',
        'swap',
        'cut #6129902 with my saw', 'cut #6129902 with my saw', 'cut #6129902 with my saw',
        'scrape #6129902 with my drawknife', 'scrape #6129902 with my drawknife', 'scrape #6129902 with my drawknife',
        'get silverwood lumber from my duffel.bag', 'put #6156457 in my duffel.bag',
        'get second silverwood deed from my rucksack'
      ])
      expect(containers['rucksack'].map { |item| item[:id] }).to eq(['6200001'])
      expect(containers['duffel.bag'].map { |item| item[:id] }).to eq(['6156457'])
      expect(messages.join).to include('left a deed for some silverwood lumber in your rucksack')
    end

    it 'steps past two lumber deeds with second and third, and taps only the raw deed' do
      containers['rucksack'] << lumber_deed(id: '6200001') << lumber_deed(id: '6200003') << deed('log', id: '6129901')

      run_clean_lumber

      deed_steps = sent.grep(/\Aget .*deed|\Aput #|\Atap/)
      expect(deed_steps).to eq(['get silverwood deed from my rucksack', 'put #6200001 in my rucksack',
                                'get second silverwood deed from my rucksack', 'put #6200003 in my rucksack',
                                'get third silverwood deed from my rucksack', 'tap #6129901',
                                'put #6156457 in my duffel.bag', 'get third silverwood deed from my rucksack'])
      expect(containers['rucksack'].map { |item| item[:id] }).to eq(%w[6200003 6200001])
      expect(containers['duffel.bag'].map { |item| item[:id] }).to eq(['6156457'])
    end

    it 'taps nothing and leaves every deed deeded when the source holds only lumber deeds' do
      containers['rucksack'] << lumber_deed(id: '6200001') << lumber_deed(id: '6200003')

      run_clean_lumber

      expect(sent).to eq(misses + [
        'get silverwood deed from my rucksack', 'put #6200001 in my rucksack',
        'get second silverwood deed from my rucksack', 'put #6200003 in my rucksack',
        'get third silverwood deed from my rucksack'
      ])
      expect(containers['rucksack'].map { |item| item[:id] }).to contain_exactly('6200001', '6200003')
      expect(hands.values.compact).to be_empty
    end

    it 'stops with the lumber deed in hand, untapped, when it cannot be put back' do
      containers['rucksack'] << lumber_deed(id: '6200001') << deed('branch', id: '6129901')
      refused_puts << '#6200001'

      run_clean_lumber

      expect(sent.last(2)).to eq(['get silverwood deed from my rucksack', 'put #6200001 in my rucksack'])
      expect(hands.values.compact.map { |item| item[:id] }).to eq(['6200001'])
      expect(messages.join).to include('could not be put back in your rucksack, so it is still in your hands')
    end

    it 'stops without a tap when the next ordinal brings back a lumber deed already put back' do
      containers['rucksack'] << lumber_deed(id: '6200001') << deed('branch', id: '6129901')
      put_place[:at] = :back # the bag left it behind the raw deed, so 'second' reaches it again

      run_clean_lumber

      expect(sent.grep(/\Atap/)).to be_empty
      expect(sent.last(2)).to eq(['get second silverwood deed from my rucksack', 'put #6200001 in my rucksack'])
      expect(containers['rucksack'].map { |item| item[:id] }).to contain_exactly('6129901', '6200001')
      expect(messages.join).to include('brought back the deed for some silverwood lumber it had put back')
    end

    it 'stops, tapping nothing, once every ordinal there is has brought a lumber deed' do
      # One place per ordinal: 20 in lich-5; specs that load earlier may set
      # $ORDINALS to 10 or 20, so the count is read, not written in.
      places = $ORDINALS.size
      lumber_deeds = (1..places).map { |n| lumber_deed(id: (6_200_000 + (2 * n)).to_s) }
      containers['rucksack'].concat(lumber_deeds) << deed('branch', id: '6129901')

      run_clean_lumber

      expect(sent.grep(/\Aget .*deed/).size).to eq(places)
      expect(sent.last).to eq("put ##{6_200_000 + (2 * places)} in my rucksack")
      expect(sent.grep(/\Atap/)).to be_empty
      expect(containers['rucksack'].size).to eq(places + 1)
      expect(messages.join).to include("the first #{places} silverwood deeds in your rucksack are lumber deeds")
    end

    it 'stops without sawing when a deed not read as lumber hands over lumber at the tap' do
      gives_lumber = held('silverwood lumber', noun: 'lumber', id: '6129902')
      containers['rucksack'] << deed('branch', id: '6129901').merge(long_name: 'a deed for a silverwood branch', material: gives_lumber)

      run_clean_lumber

      expect(sent.last).to eq('tap #6129901')
      expect(sent.grep(/\Aswap|\Acut/)).to be_empty
      expect(hands.values.compact.map { |item| item[:id] }).to eq(['6129902'])
      expect(messages.join).to include('the deed gave you silverwood lumber, which is not raw wood')
    end
  end

  describe 'cutting and scraping end (R-05, R-09, R-10, R-12, R-19)' do
    before { containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903') }

    def tool_held?(tool)
      hands.values.compact.any? { |item| item[:noun] == tool }
    end

    it 'stops after one cut, with the saw put away, when the game says the wood is not raw' do
      work_overrides['saw'] << [raw_only_line]

      run_clean_lumber

      expect(sent.grep(/\Acut/)).to eq(['cut #6129902 with my saw'])
      expect(sent).not_to include('tap #6129903')
      expect(tool_held?('saw')).to be(false)
      expect(messages.join).to include("'cut #6129902 with my saw' got 'You stop, realizing that should only be used on raw wood'")
      expect(messages.join).to include('the wood is still in your hands')
    end

    it 'stops after one scrape when the game sends nothing clean-lumber knows' do
      work_overrides['drawknife'] << []

      run_clean_lumber

      expect(sent.grep(/\Ascrape/)).to eq(['scrape #6129902 with my drawknife'])
      expect(sent).not_to include('get silverwood lumber from my duffel.bag')
      expect(tool_held?('drawknife')).to be(false)
      expect(messages.join).to include("'scrape #6129902 with my drawknife' got no reply")
    end

    it 'gives up after ten cuts that never finish' do
      10.times { work_overrides['saw'] << ['The blade vanishes as it cuts deeper into the wood.', 'Roundtime: 12 sec.'] }

      run_clean_lumber

      expect(sent.grep(/\Acut/).size).to eq(10)
      expect(sent.grep(/\Ascrape/)).to be_empty
      expect(messages.join).to include('did not finish after 10 tries')
    end

    it 'keeps cutting when another player says the done words before the roundtime line' do
      work_overrides['saw'] << ['Mallory says, "Finally you complete sawing, I see."', 'Roundtime: 10 sec.']

      run_clean_lumber

      expect(sent.grep(/\Acut #6129902/).size).to eq(4)
      expect(problems).to be_empty
    end

    it 'sends no cut and stops when the saw cannot be got' do
      missing_tools << 'saw'

      run_clean_lumber

      expect(sent.grep(/\Acut|\Ascrape/)).to be_empty
      expect(messages.join).to include('could not get your saw')
      expect(hands[:right]).to include(id: '6129902')
    end

    it 'sends no scrape and stops when the drawknife cannot be got' do
      missing_tools << 'drawknife'

      run_clean_lumber

      expect(sent.grep(/\Acut/).size).to eq(3)
      expect(sent.grep(/\Ascrape/)).to be_empty
      expect(messages.join).to include('could not get your drawknife')
    end

    it 'asks DRCC not to exit when a tool is missing, so clean-lumber can say where the wood is' do
      run_clean_lumber

      expect(DRCC).to have_received(:get_crafting_item).with('saw', 'duffel bag', %w[saw], anything, true).twice
      expect(DRCC).to have_received(:get_crafting_item).with('drawknife', 'duffel bag', %w[saw], anything, true).twice
    end
  end

  describe 'the GET reply (R-12)' do
    it "reads 'I could not find what you were referring to.' as none of that size left" do
      containers['rucksack'] << deed('branch', id: '6129901')
      could_not_gets << 'stick'

      run_clean_lumber

      expect(sent.first(2)).to eq(['get silverwood stick from my rucksack', 'get silverwood log from my rucksack'])
      expect(sent).to include('tap #6129901')
    end

    it 'does not end the run when another player says the not-found words during a GET' do
      containers['rucksack'] << deed('branch', id: '6129901')
      speech['get silverwood deed from my rucksack'] = ['Mallory whispers, "What were you thinking?"']

      run_clean_lumber

      expect(sent).to include('tap #6129901')
    end
  end

  describe 'storing the lumber by id (R-02, R-13, R-20)' do
    def stored_ids(word = 'duffel.bag')
      containers[word].map { |item| item[:id] }
    end

    def store_steps
      sent.grep(/lumber from|\Aget #\d+ from|\Acombine|\Aput #\d+ in my duffel/)
    end

    it 'stores the first stack by id and builds on it by id, as in the real run' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903') << deed('limb', id: '6129905')

      run_clean_lumber

      expect(store_steps).to eq(['get silverwood lumber from my duffel.bag', 'put #6156457 in my duffel.bag',
                                 'get #6156457 from my duffel.bag', 'combine #6163911 with #6156457', 'put #6164713 in my duffel.bag',
                                 'get #6164713 from my duffel.bag', 'combine #6168000 with #6164713', 'put #6164714 in my duffel.bag'])
      expect(stored_ids).to eq(['6164714'])
      expect(hands.values.compact).to be_empty
    end

    it 'adds the first lumber to a stack already in the storage container' do
      containers['duffel.bag'] << held('silverwood lumber', noun: 'lumber', id: '5000001')
      containers['rucksack'] << deed('branch', id: '6129901')

      run_clean_lumber

      expect(store_steps).to eq(['get silverwood lumber from my duffel.bag', 'combine #6156457 with #5000001', 'put #6164713 in my duffel.bag'])
      expect(stored_ids).to eq(['6164713'])
    end

    it 'puts the full stack back and starts a new one at 75 pieces, then builds on the new one' do
      containers['duffel.bag'] << held('silverwood lumber', noun: 'lumber', id: '5000001')
      full_stacks << '5000001'
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')

      run_clean_lumber

      expect(store_steps).to eq(['get silverwood lumber from my duffel.bag', 'combine #6156457 with #5000001',
                                 'put #5000001 in my duffel.bag', 'put #6156457 in my duffel.bag',
                                 'get #6156457 from my duffel.bag', 'combine #6163911 with #6156457', 'put #6164713 in my duffel.bag'])
      expect(stored_ids).to contain_exactly('5000001', '6164713')
      expect(messages.join).to include("the stack of lumber in your duffel.bag can't take this lumber without passing 75 pieces; starting a new one")
      expect(hands.values.compact).to be_empty
    end

    it 'gets the stack by name again when its id is no longer in the storage container' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')
      stack_moves = lambda do |command|
        next unless command == 'get #6156457 from my duffel.bag'

        stack = containers['duffel.bag'].find { |item| item[:id] == '6156457' }
        stack[:id] = '6156499' if stack
      end
      allow(DRC).to receive(:bput) do |command, *patterns|
        stack_moves.call(command)
        model_bput(send_command(command), patterns)
      end

      run_clean_lumber

      expect(store_steps).to include('get #6156457 from my duffel.bag', 'get silverwood lumber from my duffel.bag', 'combine #6163911 with #6156499')
      expect(stored_ids).to eq(['6164713'])
    end

    it 'stops with both stacks in hand when COMBINE gets a reply clean-lumber does not know' do
      containers['duffel.bag'] << held('silverwood lumber', noun: 'lumber', id: '5000001')
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')
      allow(DRC).to receive(:bput) do |command, *patterns|
        lines = command.start_with?('combine') ? ['Those items cannot be combined.'] : send_command(command)
        events << command if command.start_with?('combine')
        model_bput(lines, patterns)
      end

      run_clean_lumber

      expect(sent.grep(/\Atap/)).to eq(['tap #6129901'])
      expect(hands.values.compact.map { |item| item[:id] }).to contain_exactly('6156457', '5000001')
      expect(messages.join).to include("'combine #6156457 with #5000001' got no reply").and include('both stacks are in your hands')
    end

    it 'uses the worn storage container by its id, and the source word when that is not worn' do
      $worn_items = [OpenStruct.new(name: 'heavy silk duffel bag', noun: 'bag', id: '5642046')]
      containers['#5642046'] = containers.delete('duffel.bag')
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')

      run_clean_lumber

      expect(sent).to include('get silverwood deed from my rucksack', 'get silverwood lumber from #5642046', 'put #6156457 in #5642046',
                              'get #6156457 from #5642046', 'put #6164713 in #5642046')
      expect(containers['#5642046'].map { |item| item[:id] }).to eq(['6164713'])
    end
  end

  describe 'telling the user what happened (R-06, R-21)' do
    it 'says it found nothing, and how to name the container, when the source word matches no worn container (real run 1)' do
      $parsed_args = OpenStruct.new(type: 'silverwood', source: 'duffel', storage: 'duffel')

      run_clean_lumber

      expect(messages).to eq(["clean-lumber: found no silverwood stick, log, branch, limb, deed in your duffel, so nothing was done. No worn container matches 'duffel': it must be the container's noun, or adjective.noun such as duffel.bag."])
    end

    it 'says it found nothing, without the naming hint, when the source is a worn container' do
      $worn_items = [OpenStruct.new(name: 'heavy silk duffel bag', noun: 'bag', id: '5642046')]
      $parsed_args = OpenStruct.new(type: 'silverwood', source: 'duffel.bag', storage: 'duffel.bag')

      run_clean_lumber

      expect(sent.first).to eq('get silverwood stick from #5642046')
      expect(messages).to eq(['clean-lumber: found no silverwood stick, log, branch, limb, deed in your duffel.bag, so nothing was done.'])
    end

    it 'reports each piece and closes with the count' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')

      run_clean_lumber

      expect(messages).to eq(['clean-lumber: cleaned the silverwood branch into lumber (1 so far).',
                              'clean-lumber: cleaned the silverwood log into lumber (2 so far).',
                              'clean-lumber: done. Cleaned 2 pieces of silverwood into lumber, in your duffel.bag.'])
    end

    it 'says how much was cleaned when it stops partway' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')
      tap_answers.push(:hall, :not_a_hall)

      run_clean_lumber

      expect(messages.last).to eq('clean-lumber: cleaned 1 piece of silverwood before stopping.')
    end

    it 'does not say the lumber is stored when a store step stopped with it in hand' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')
      allow(DRC).to receive(:bput) do |command, *patterns|
        lines = command == 'put #6164713 in my duffel.bag' ? [what_line] : send_command(command)
        events << command if command == 'put #6164713 in my duffel.bag'
        model_bput(lines, patterns)
      end

      run_clean_lumber

      expect(messages.last).to eq('clean-lumber: cleaned 1 piece of silverwood before stopping.')
      expect(hands.values.compact.map { |item| item[:id] }).to eq(['6164713'])
    end

    it 'says the only deeds were lumber deeds, not that the container word is wrong' do
      containers['rucksack'] << deed('lumber', id: '6200001') << deed('lumber', id: '6200003')

      run_clean_lumber

      expect(messages.last).to eq('clean-lumber: nothing to clean: the only silverwood deeds in your rucksack are lumber deeds, left deeded.')
      expect(messages.join).not_to include('found no')
    end

    it 'adds no summary when it stops before cleaning anything' do
      containers['rucksack'] << deed('branch', id: '6129901')
      tap_answers << :not_a_hall

      run_clean_lumber

      expect(messages.size).to eq(1)
      expect(messages.first).to include('the deed was not redeemed')
    end

    it 'gives help a summary and says what the container words must be' do
      definitions = nil
      allow(lumber).to receive(:parse_args) do |defs|
        definitions = defs
        $parsed_args
      end

      run_clean_lumber

      args = definitions.first.to_h { |arg| [arg[:name], arg] }
      expect(args['script_summary']).to include(optional: true)
      expect(args['script_summary'][:description]).to include('A deed whose GET reply names lumber stays deeded')
        .and include('a new stack starts when the next piece would pass 75')
      expect(args['storage'][:description]).to include('a new stack starts when the next piece would pass 75')
      expect(args['source'][:description]).to include('duffel.bag')
    end
  end

  describe "Saelia's 17-deed run, replayed (R-07, R-16)" do
    # The duffel bag held 5 branch, 8 log and 4 limb silverwood deeds
    # (LOOK at 13:44:59), taken in this order from 13:45:11 to 14:03:33.
    let(:order) { %w[branch log limb log limb log log log branch log branch branch limb branch log limb log] }

    before do
      order.each_with_index { |noun, i| containers['rucksack'] << deed(noun, id: (6_200_101 + (2 * i)).to_s) }
      next_lumber_ids.replace((1..17).map { |i| (6_300_000 + i).to_s })
      next_stack_ids.replace((1..16).map { |i| (6_400_000 + i).to_s })
    end

    it 'cleans all 17 into one stack in the storage container and leaves the source empty' do
      run_clean_lumber

      expect(sent.grep(/\Atap/).size).to eq(17)
      expect(containers['rucksack']).to be_empty
      expect(containers['duffel.bag'].map { |item| item[:id] }).to eq(['6400016'])
      expect(hands.values.compact).to be_empty
      expect(messages.last).to eq('clean-lumber: done. Cleaned 17 pieces of silverwood into lumber, in your duffel.bag.')
      expect(problems).to be_empty
    end

    it 'gets deeds only from the source and puts lumber only in the storage container' do
      run_clean_lumber

      expect(sent.grep(/deed from/)).to all(end_with('from my rucksack'))
      expect(sent.grep(/\Aput #/)).to all(end_with('in my duffel.bag'))
      expect(sent.grep(/\Aget #\d+ from|lumber from/)).to all(end_with('from my duffel.bag'))
    end

    it 'builds each combine on the stack the last one made' do
      run_clean_lumber

      combines = sent.grep(/\Acombine/)
      expect(combines.size).to eq(16)
      expect(combines.first).to eq('combine #6300002 with #6300001')
      expect(combines.last).to eq('combine #6300017 with #6400015')
    end
  end

  describe 'which belt holds the tools (#1420, R-16)' do
    before { containers['rucksack'] << deed('branch', id: '6129901') }

    it 'uses the shaping belt when one is set' do
      shaping = { 'name' => 'toolbelt', 'items' => ['drawknife'] }
      $test_settings.shaping_belt = shaping

      run_clean_lumber

      expect(DRCC).to have_received(:get_crafting_item).with('drawknife', 'duffel bag', %w[saw], shaping, true)
      expect(DRCC).to have_received(:stow_crafting_item).with('drawknife', 'duffel bag', shaping)
    end

    it 'falls back to the engineering belt when no shaping belt is set' do
      run_clean_lumber

      expect(DRCC).to have_received(:get_crafting_item).with('drawknife', 'duffel bag', %w[saw], $test_settings.engineering_belt, true)
      expect(DRCC).to have_received(:stow_crafting_item).with('saw', 'duffel bag', $test_settings.engineering_belt)
    end
  end

  describe 'waiting on the hands, not the clock (R-17)' do
    it 'sends the next command straight after the tap and after the swap, with no fixed pause' do
      containers['rucksack'] << deed('branch', id: '6129901') << deed('log', id: '6129903')

      run_clean_lumber

      after_tap_or_swap = events.each_cons(2).select { |first, _| first.is_a?(String) && first.match?(/\A(tap|swap)\b/) }
      expect(after_tap_or_swap.map(&:last)).to eq(['swap', 'cut #6129902 with my saw', 'swap', 'cut #6129904 with my saw'])
    end

    it 'keeps looking for the branch in the right hand when the swap shows late' do
      containers['rucksack'] << deed('branch', id: '6129901')
      late_swap_sleeps << 3

      run_clean_lumber

      expect(sent).to include('swap', 'cut #6129902 with my saw')
      expect(problems).to be_empty
    end
  end
end
