# frozen_string_literal: true

require 'ostruct'

load_lic_class('theurgy.lic', 'TheurgyActions')

# #8664: a paid ORDER at a bar was followed by its pickup whatever the
# merchant said. On "You don't have enough money to afford that!" nothing
# is put on the bar, so the GET took whatever another customer had left
# there, and buy_into_hand, judging by the hand, took that for the
# purchase. An explicit refusal now stops before the pickup and says why;
# any other reply, or none, still picks up, as the order may have gone
# through. Each ORDER still goes out once (no_resend).
#
# Game lines:
# - Shard wine, refused: "You don't have enough money to afford that!"
#   (player log, 2026-12-22, `order 10` at Shard's tavern; the old code
#   then sent `get wine on bar` and got "What were you referring to?").
# - Shard wine, bought: "The publican places a flute of silver wine on the
#   bar.  You pay him 35 dokoras for it." then "You get a flute of silver
#   wine from atop a bar." (player log, 2026-05-31).
# - Taffelberries: no log holds a reply to `order 14`; the refusal is taken
#   to be the same game line as the Shard publican's (ORDER_REFUSED).
# - Parchment: no log holds a reply to `order 4 from monk`; the refusal
#   shape is another merchant's (player log, 2022-01-09).
# Where a command gets no line, bput returns '' as on its timeout; no game
# line is claimed.
RSpec.describe TheurgyActions, 'a purchase the merchant refuses' do
  include GameLineFeed

  wine_refused = "You don't have enough money to afford that!"
  wine_ordered = 'The publican places a flute of silver wine on the bar.  You pay him 35 dokoras for it.'
  wine_got = 'You get a flute of silver wine from atop a bar.'
  parchment_refused = "You realize you don't have enough.  The attendant looks at your pitiful bribe and closes " \
                      'the door without another word.'

  let(:actions) do
    described_class.allocate.tap do |a|
      a.instance_variable_set(:@settings, OpenStruct.new)
      a.instance_variable_set(:@data, {})
      a.instance_variable_set(:@hometown, 'Shard')
      a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
    end
  end

  let(:messages) { [] }
  let(:fputs) { [] }

  before do
    allow(DRC).to receive(:message) { |text| messages << text }
    allow(actions).to receive(:pause)
    allow(actions).to receive(:fput) { |command| fputs << command }
  end

  describe '#buy_wine_shard' do
    it 'sends the ORDER once and no GET when the publican refuses for lack of money' do
      sent = bput_replying_to('order 10' => [wine_refused])

      expect(actions.buy_wine_shard).to be(false)

      expect(sent).to eq(['order 10'])
      expect(DRC).to have_received(:bput).with('order 10', hash_including('no_resend' => true), any_args).once
    end

    it 'gets the flute off the bar when the publican places it' do
      sent = bput_replying_to('order 10' => [wine_ordered], 'get wine on bar' => [wine_got])

      expect(actions.buy_wine_shard).to be(true)

      expect(sent).to eq(['order 10', 'get wine on bar'])
    end

    # The order may have gone through with a reply bput didn't know, and
    # left a paid flute on the bar: buy_into_hand judges by the hand.
    it 'still gets the wine off the bar when the ORDER gets no reply' do
      sent = bput_replying_to({})

      expect(actions.buy_wine_shard).to be(true)

      expect(sent).to eq(['order 10', 'get wine on bar'])
    end
  end

  describe '#buy_taffelberries' do
    it 'sends the ORDER once and no GET when the merchant refuses for lack of money' do
      sent = bput_replying_to('order 14' => [wine_refused])

      expect(actions.buy_taffelberries).to be(false)

      expect(sent).to eq(['order 14'])
      expect(DRC).to have_received(:bput).with('order 14', hash_including('no_resend' => true), any_args).once
      expect(fputs).to be_empty
    end

    # No log holds the line that the berries were put on the bar.
    it 'still gets the berries when the ORDER gets no reply' do
      sent = bput_replying_to({})

      expect(actions.buy_taffelberries).to be(true)

      expect(sent).to eq(['order 14'])
      expect(fputs).to eq(['get taffelberries'])
    end
  end

  describe '#buy_parchment' do
    it 'sends the ORDER once and does not unroll when the monk refuses for lack of money' do
      sent = bput_replying_to('read placard' => ['The placard reads...'], 'order 4 from monk' => [parchment_refused])

      expect(actions.buy_parchment).to be(false)

      expect(sent).to eq(['read placard', 'order 4 from monk'])
      expect(DRC).to have_received(:bput).with('order 4 from monk', hash_including('no_resend' => true), any_args).once
    end

    it 'still unrolls the parchment when the ORDER gets no reply' do
      sent = bput_replying_to('read placard' => ['The placard reads...'])

      expect(actions.buy_parchment).to be(true)

      expect(sent).to eq(['read placard', 'order 4 from monk', 'unroll my parchment'])
    end
  end

  # buy_supply's loop: a refusal ends the buying of that supply with one
  # line that says why, not a second "no wine came to hand" on top of it.
  describe 'buying Shard wine to its target' do
    let(:wine_shop) { { 'id' => 9753, 'price' => 35, 'method' => 'buy_wine_shard' } }
    let(:wine) { { name: 'wine', shop: wine_shop, parts: 1, count: 0, restock: true, target: 3 } }

    before do
      allow(actions).to receive(:safe_walk_to).and_return(true)
      allow(actions).to receive(:stow_bought) do
        $right_hand = nil
        $hand_item_ids.delete(:right)
        true
      end
    end

    # Each command's lines, as the game sends them; a GET that gets the
    # flute puts it in the right hand with the next id.
    def bar_replies(order_line, get_line)
      next_id = 90_001
      sent = []
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        line = command == 'order 10' ? order_line : get_line
        if command == 'get wine on bar'
          $right_hand = 'flute of silver wine'
          $hand_item_ids[:right] = ['flute of silver wine', next_id.to_s]
          $hand_nouns['flute of silver wine'] = 'wine'
          next_id += 1
        end
        game_reply([line], patterns)
      end
      sent
    end

    it 'orders once, gets nothing, says the merchant refused and buys no more wine' do
      sent = bar_replies(wine_refused, wine_got)

      actions.buy_supply(wine)

      expect(sent).to eq(['order 10'])
      expect(wine[:count]).to eq(0)
      expect(messages).to eq([
                               "Theurgy: couldn't buy wine at its shop (room 9753) in Shard: the merchant refused the order, " \
                               "as you don't have enough money on hand; not buying more wine."
                             ])
    end

    it 'buys each wine to the target when the publican places them' do
      sent = bar_replies(wine_ordered, wine_got)

      actions.buy_supply(wine)

      expect(sent).to eq(['order 10', 'get wine on bar'] * 3)
      expect(wine[:count]).to eq(3)
      expect(messages).to be_empty
    end
  end
end
