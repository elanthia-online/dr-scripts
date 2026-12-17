# frozen_string_literal: true

require 'ostruct'
require 'yaml'
require_relative 'spec_helper'

load_lic_class('workorders.lic', 'WorkOrders')
load_lic_class('taskmaster.lic', 'TaskMaster')

# data/base-crafting.yaml repair_replies: what a repairer answers when handed a
# tool, read by workorders and taskmaster. Each entry is a pattern as DRC.bput
# takes one (a string becomes /entry/i), so these specs match them that way,
# against lines the game sent.
RSpec.describe 'base-crafting.yaml repair_replies' do
  # Loaded the safe way, as a spec or tool reading the data file would: no
  # Ruby-specific tags in it.
  let(:replies) { YAML.load_file(File.expand_path('../data/base-crafting.yaml', __dir__), aliases: true)['repair_replies'] }

  def bput_match?(pattern, line)
    line.match?(pattern.is_a?(Regexp) ? pattern : /#{pattern}/i)
  end

  # Rangu (Hollow Eve 2026, log 6100:9659, 9661) and Catrox (Byd, 2026-11-19
  # 08:21:52 and 2026-11-18 23:03:03).
  let(:rangu_quote) { "Rangu looks over the mortar and says, \"That will cost 240 Kronars to repair.  Just give it to me again if you want, and I'll have it ready in 1 roisaen.\"" }
  let(:catrox_quote) { "Catrox looks over the needles and says, \"That will cost 4036 Kronars to repair.  Just give it to me again if you want, and I'll have it ready in 3 roisaen.\"" }
  let(:rangu_ticket) { "You hand Rangu 240 Kronars and he gives you back a repair ticket.  Rangu says, \"I should be having that done for you in about 1 roisaen.  Don't lose this ticket!  You must have it to reclaim your mortar.\"" }
  let(:no_scratch) { "Catrox shrugs and says, \"There isn't a scratch on that, and I'm not one to rob you.\"" }
  # LOOK AT a ticket (Mithandres, 2026-01-03 00:55:40).
  let(:ticket_ready) { 'Looking at the Granzer ticket you see it is for a small demonscale shield pyrographed with a map of the Blasted Plains.  You recall that your shield should be ready by now.' }

  it 'matches both repairers\' quotes, cost included, with the quote pattern' do
    expect(bput_match?(replies['quote'], rangu_quote)).to be(true)
    expect(bput_match?(replies['quote'], catrox_quote)).to be(true)
    expect(rangu_quote[/#{replies['quote']}/i]).to start_with('cost 240 Kronars')
  end

  it 'lists the quote ahead of its bare prompt among the answers to the first give, so what bput hands back carries the cost' do
    offered = replies['offered']
    expect(offered).to include(replies['quote'], replies['prompt'])
    expect(offered.index(replies['quote'])).to be < offered.index(replies['prompt'])
    first = offered.find { |pattern| bput_match?(pattern, rangu_quote) }
    expect(rangu_quote[/#{first}/i]).to match(/240 Kronars/)
  end

  it 'has the prompt in both repairers\' quotes and in Fang Cove\'s wording, and not in a refusal' do
    # Fang Cove's wording, as crossing-repair and mining-buddy match it.
    [rangu_quote, catrox_quote, 'If you agree, give it to me again'].each { |line| expect(bput_match?(replies['prompt'], line)).to be(true) }
    expect(bput_match?(replies['prompt'], no_scratch)).to be(false)
  end

  it 'answers the first give for a tool with no wear, and declines it' do
    expect(replies['offered'].any? { |pattern| bput_match?(pattern, no_scratch) }).to be(true)
    expect(replies['declined'].any? { |pattern| bput_match?(pattern, no_scratch) }).to be(true)
  end

  it 'does not decline a quote' do
    expect(replies['declined'].none? { |pattern| bput_match?(pattern, rangu_quote) || bput_match?(pattern, catrox_quote) }).to be(true)
  end

  it 'finds the ticket in the answer to the second give' do
    expect(bput_match?(replies['ticket'], rangu_ticket)).to be(true)
    expect(bput_match?(replies['ticket'], rangu_quote)).to be(false)
  end

  # LOOK AT a stowed Catrox ticket whose tool is not done yet (Cithrin,
  # 2026-11-20 07:59:19).
  let(:ticket_not_ready) { 'Looking at the Catrox ticket you see it is for a loimic slender awl.  You recall that your awl should be ready any moment now.' }

  it 'tells a ready ticket apart: the ready pattern matches it, and both match a ticket look' do
    expect(bput_match?(replies['ready'], ticket_ready)).to be(true)
    expect(bput_match?(replies['not_ready'], ticket_ready)).to be(true)
  end

  it 'reads a ticket not ready yet as a look that is not ready' do
    expect(bput_match?(replies['not_ready'], ticket_not_ready)).to be(true)
    expect(bput_match?(replies['ready'], ticket_not_ready)).to be(false)
  end

  it 'holds only strings, so every pattern loads without Ruby tags' do
    patterns = replies.values.flatten
    expect(patterns).to all(be_a(String))
    expect { patterns.each { |pattern| Regexp.new(pattern) } }.not_to raise_error
  end

  # A town repairer's answers to a tool, as crossing-repair's REPAIR_REPLIES match
  # them (Fang Cove's Osmandikar among them, the first of its base-town.yaml repairers).
  let(:not_damaged) { "Osmandikar says, \"Lucky for you!  That isn't damaged!\"" }
  let(:wrong_material) { 'Osmandikar says, "I don\'t work on those here."' }

  it "answers the first give for Fang Cove's tool with no wear, and declines it" do
    expect(replies['offered'].any? { |pattern| bput_match?(pattern, not_damaged) }).to be(true)
    expect(replies['declined'].any? { |pattern| bput_match?(pattern, not_damaged) }).to be(true)
  end

  it 'answers the first give for a tool of the wrong material, and does not decline it (a refusal, not no wear)' do
    expect(replies['offered'].any? { |pattern| bput_match?(pattern, wrong_material) }).to be(true)
    expect(replies['declined'].none? { |pattern| bput_match?(pattern, wrong_material) }).to be(true)
  end

  # A ticket handed in: taken (Kurtus, 2026-11-18 23:15:27; crossing-repair
  # also takes "takes your ticket"), or not (crossing-repair's turn_in_ticket).
  it 'tells a ticket taken from one not taken' do
    taken = ['You hand Catrox your ticket and are handed back a large purpleheart bowl edged with ivory.', 'The clerk takes your ticket and hands you a hammer.']
    not_taken = ['The clerk says, "That one is almost done."', 'Rangu says, "Well that isn\'t gonna be done for a while yet."', "That's not ready yet.", "What is it you're trying to give?"]
    taken.each do |line|
      expect(replies['ticket_handed'].any? { |pattern| bput_match?(pattern, line) }).to be(true)
      expect(replies['ticket_not_taken'].none? { |pattern| bput_match?(pattern, line) }).to be(true)
    end
    not_taken.each do |line|
      expect(replies['ticket_not_taken'].any? { |pattern| bput_match?(pattern, line) }).to be(true)
      expect(replies['ticket_handed'].none? { |pattern| bput_match?(pattern, line) }).to be(true)
    end
  end

  it 'has exactly the keys both scripts read, lists where they read lists' do
    [WorkOrders, TaskMaster].each do |script|
      expect(replies.keys).to match_array(script::REPAIR_REPLY_KEYS)
      expect(replies.select { |_key, value| value.is_a?(Array) }.keys).to match_array(script::REPAIR_REPLY_LISTS)
    end
  end

  # Leth Deriel's repairer quotes in another wording, the cost ending "to do
  # so", and turns the second give down for coin in her own words (log of
  # 2026-12-11, as repair.lic's REPAIR_QUOTE and NO_COIN take them).
  let(:verrys_quote) do
    %(The Crafty Lady Verrys looks over the hauberk and says, "I could repair that in about 10 roisaen, ) +
      %(and it would cost 243909 Kronars to do so.  If you agree, give it to me again.")
  end
  let(:verrys_no_coin) { %(Crafty Lady Verrys shakes her head with a sigh.  "Sorry, sir, but you don't have the coin for that.") }
  # The other repairers' wording (log of 2026-12-09, repair.lic's
  # NO_COIN).
  let(:catrox_no_coin) { %(Catrox mutters, "You will need more coin if I am to be repairing that!") }

  it "matches Verrys' quote with the quote pattern, cost first, so workorders reads her price" do
    matched = verrys_quote[/#{replies['quote']}/i]

    expect(matched).to start_with('cost 243909 Kronars to do so.')
    expect(WorkOrders.allocate.send(:repair_cost_copper, matched)).to eq(243_909)
  end

  it "hands back Verrys' cost from the answers to the first give, not her bare prompt" do
    first = replies['offered'].find { |pattern| bput_match?(pattern, verrys_quote) }

    expect(WorkOrders.allocate.send(:repair_cost_copper, verrys_quote[/#{first}/i])).to eq(243_909)
  end

  it 'does not decline, and is not a ticket in, Verrys\' quote' do
    expect(replies['declined'].none? { |pattern| bput_match?(pattern, verrys_quote) }).to be(true)
    expect(bput_match?(replies['ticket'], verrys_quote)).to be(false)
    expect(bput_match?(replies['need_coin'], verrys_quote)).to be(false)
  end

  # Every quote line the repair specs hand workorders, taskmaster or
  # repair in the "to repair" wording, the comma in a cost
  # included: each still matched, its cost first and read whole.
  {
    'Rangu, 240 Kronars'     => [%(Rangu looks over the mortar and says, "That will cost 240 Kronars to repair.  Just give it to me again if you want, and I'll have it ready in 1 roisaen."), 240],
    'Catrox, 4036 Kronars'   => [%(Catrox looks over the needles and says, "That will cost 4036 Kronars to repair.  Just give it to me again if you want, and I'll have it ready in 3 roisaen."), 4036],
    'Catrox, 243909 Kronars' => [%(Catrox looks over the hauberk and says, "That will cost 243909 Kronars to repair.  Just give it to me again if you want, and I'll have it ready in 10 roisaen."), 243_909],
    'a clerk, 190 Dokoras'   => [%(A clerk looks over the cauldron and says, "That will cost 190 Dokoras to repair.  Just give it to me again if you want, and I'll have it ready in 1 roisaen."), 190],
    'a cost with a comma'    => ['cost 4,447 Kronars to repair.  Just give it to me again', 4447]
  }.each do |who, (line, cost)|
    it "still matches the quote in the \"to repair\" wording (#{who}), cost first" do
      matched = line[/#{replies['quote']}/i]

      expect(matched).to start_with('cost ')
      expect(WorkOrders.allocate.send(:repair_cost_copper, matched)).to eq(cost)
    end
  end

  it 'reads both refusals for coin, Verrys\' and the other repairers\', as need_coin' do
    expect(bput_match?(replies['need_coin'], verrys_no_coin)).to be(true)
    expect(bput_match?(replies['need_coin'], catrox_no_coin)).to be(true)
  end

  it 'reads no quote, ticket or no-wear answer as need_coin' do
    [rangu_quote, catrox_quote, verrys_quote, rangu_ticket, no_scratch, not_damaged].each do |line|
      expect(bput_match?(replies['need_coin'], line)).to be(false)
    end
  end

  it 'takes neither refusal for coin as an answer to the first give, a decline or a ticket' do
    [verrys_no_coin, catrox_no_coin].each do |line|
      expect(replies['offered'].none? { |pattern| bput_match?(pattern, line) }).to be(true)
      expect(replies['declined'].none? { |pattern| bput_match?(pattern, line) }).to be(true)
      expect(bput_match?(replies['ticket'], line)).to be(false)
    end
  end

  it 'is taken whole by both scripts, no key from the shipped file' do
    [WorkOrders, TaskMaster].each do |script|
      reader = script.allocate
      allow(reader).to receive(:get_data).with('crafting').and_return(OpenStruct.new('repair_replies' => replies))
      allow(reader).to receive(:shipped_repair_replies).and_raise('read the shipped file')

      expect(reader.send(:repair_replies)).to eq(replies)
    end
  end
end
