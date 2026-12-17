require 'fileutils'
require 'ostruct'
require 'tmpdir'

require_relative 'spec_helper'
require_relative 'support/repair_default_use_examples'

load_lic_class('crossing-repair.lic', 'CrossingRepair')

RSpec.describe CrossingRepair do
  let(:repair) { CrossingRepair.allocate }
  let(:equipment_manager) { double('EquipmentManager', get_item?: true, empty_hands: true) }
  let(:granzer) { { 'name' => 'Granzer', 'id' => 2_102_051 } }
  let(:mortar) { OpenStruct.new(short_name: 'mortar') }
  let(:bowl) { OpenStruct.new(short_name: 'bowl') }

  # Game responses keyed by command; anything unlisted times out ('').
  let(:responses) { {} }

  before do
    repair.instance_variable_set(:@equipment_manager, equipment_manager)
    # No belts or toolsets set, as #initialize builds them from such settings.
    repair.instance_variable_set(:@toolbelts_list, [])
    repair.instance_variable_set(:@toolset_list, [])
    allow(DRC).to receive(:bput) { |command, *_matches| responses.fetch(command, '') }
    allow(DRC).to receive(:message)
    allow(DRCT).to receive(:walk_to).and_return(true)
    $right_hand = nil
    $left_hand = nil
  end

  after do
    $right_hand = nil
    $left_hand = nil
  end

  # Each command answers with the next game line, matched against the script's
  # own match list the way bput does: the matched text, or '' (a timeout).
  def game_says(lines_by_command)
    allow(DRC).to receive(:bput) do |command, *matches|
      line = Array(lines_by_command[command]).shift.to_s
      hit = matches.flatten.map { |m| m.is_a?(Regexp) ? m : /#{m}/i }.lazy.map { |m| line.match(m) }.find(&:itself)
      hit ? hit[0] : ''
    end
  end

  describe '#repair' do
    it 'reports failure when an undamaged item cannot be put back' do
      responses['give my mortar to Granzer'] = "I will not repair something that isn't broken"
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      expect(repair.repair('Granzer', mortar)).to be false
    end

    it 'continues past an item the character does not have' do
      allow(equipment_manager).to receive(:get_item?).and_return(false)

      expect(repair.repair('Granzer', mortar)).to be true
    end

    it 'reports failure when the repair ticket cannot be stowed' do
      responses['give my mortar to Granzer'] = 'Just give it to me again'
      responses['give Granzer'] = "Please don't lose this ticket!"
      $right_hand = 'marble mortar'
      allow(DRCI).to receive(:stow_item?).with('ticket').and_return(false)

      expect(repair.repair('Granzer', mortar)).to be false
    end

    it 'gives the item again when the repairer asks for agreement (Fang Cove wording)' do
      responses['give my mortar to Granzer'] = 'If you agree, give it to me again'
      responses['give Granzer'] = "Please don't lose this ticket!"
      $right_hand = 'marble mortar'
      allow(DRCI).to receive(:stow_item?).with('ticket').and_return(true)
      allow(repair).to receive(:fput)

      expect(repair.repair('Granzer', mortar)).to be true
      expect(DRC).to have_received(:bput).with('give Granzer', any_args)
      expect(equipment_manager).not_to have_received(:empty_hands)
    end

    it 'tries to clear its hands when the give gets no recognised response' do
      expect(equipment_manager).to receive(:empty_hands).and_return(false)

      expect(repair.repair('Granzer', mortar)).to be false
    end

    # The "You hand ... <repairer>" match was compared as a plain String, ".*"
    # and all, so it never took its branch. The line is illustrative (no logged
    # reply of this shape is on file); any reply that reaches only this pattern
    # now stows the ticket.
    it "stows the ticket when the reply is a 'You hand <repairer>' line" do
      game_says('give my mortar to Granzer' => 'You hand Granzer a marble mortar.')
      allow(DRCI).to receive(:stow_item?).with('ticket').and_return(true)

      expect(repair.repair('Granzer', mortar)).to be true
      expect(DRCI).to have_received(:stow_item?).with('ticket')
      expect(equipment_manager).not_to have_received(:empty_hands)
    end

    it "matches the 'You hand' line on the repairer's name taken literally" do
      game_says('give my mortar to Shh.yris' => "You hand Shh'yris a marble mortar.")
      allow(DRCI).to receive(:stow_item?).with('ticket')

      repair.repair('Shh.yris', mortar)
      expect(DRCI).not_to have_received(:stow_item?)
    end

    it 'gives at most four times, then puts the item back, while the repairer keeps asking for it again' do
      game_says('give my mortar to Granzer' => 'Just give it to me again', 'give Granzer' => 'Just give it to me again')
      $right_hand = 'marble mortar'
      allow(repair).to receive(:fput)

      expect(repair.repair('Granzer', mortar)).to be true
      expect(DRC).to have_received(:bput).with('give my mortar to Granzer', any_args).once
      expect(DRC).to have_received(:bput).with('give Granzer', any_args).exactly(3).times
      expect(DRC).to have_received(:message).with('*** Granzer still asked for your mortar again after 4 gives. Putting it back, unrepaired. ***')
      expect(equipment_manager).to have_received(:empty_hands)
    end
  end

  # Evro 2026-12-11: Verrys quoted 243,909 Kronars for a hauberk, the second
  # give was refused for coin, and the run waited out a 15 s timeout before
  # wearing it again unrepaired.
  describe '#repair when the repairer wants more coin than is on hand' do
    let(:hauberk) { OpenStruct.new(short_name: "ka'hurst.hauberk", name: 'hauberk') }
    let(:quote) do
      %(The Crafty Lady Verrys looks over the hauberk and says, "I could repair that in about 10 roisaen, ) +
        %(and it would cost 243909 Kronars to do so.  If you agree, give it to me again.")
    end
    let(:no_coin) { %(Crafty Lady Verrys shakes her head with a sigh.  "Sorry, sir, but you don't have the coin for that.") }
    let(:ticket) do
      %(You hand the Crafty Lady Verrys 243909 Kronars, and she gives you back a repair ticket.  ) +
        %(She says, "This should be ready in about 10 roisaen.  Please don't lose this ticket!")
    end
    let(:settings) { OpenStruct.new(hometown: 'Crossing') }

    before do
      repair.instance_variable_set(:@settings, settings)
      repair.instance_variable_set(:@hometown_data, { 'deposit' => { 'id' => 1 } })
      repair.instance_variable_set(:@repair_room, 19_073)
      allow(repair).to receive(:fput)
      allow(DRCI).to receive(:stow_item?).with('ticket').and_return(true)
      $right_hand = "ka'hurst hauberk"
    end

    it 'fetches the quoted cost, walks back and hands the item in again' do
      lines = { "give my ka'hurst.hauberk to Verrys" => [quote, quote], 'give Verrys' => [no_coin, ticket] }
      game_says(lines)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCM).to have_received(:ensure_copper_on_hand).with(243_909, settings).once
      expect(DRCT).to have_received(:walk_to).with(19_073)
      expect(equipment_manager).to have_received(:get_item?).once
      expect(DRCI).to have_received(:stow_item?).with('ticket')
      expect(equipment_manager).not_to have_received(:empty_hands)
    end

    it 'recognises the refusal, so no reply waits out the bput timeout' do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

      repair.repair('Verrys', hauberk)
      expect(DRC).to have_received(:bput).with('give Verrys', any_args) do |_command, *matches|
        expect(matches.flatten.any? { |m| no_coin.match?(m.is_a?(Regexp) ? m : /#{m}/i) }).to be true
      end
    end

    it "puts the item back on with a clear message when the bank can't cover it" do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRC).to have_received(:message).with(/Could not repair your ka'hurst.hauberk: Verrys asks 243909 copper and the bank couldn't cover it/)
      expect(equipment_manager).to have_received(:empty_hands)
      expect(DRC).to have_received(:bput).with("give my ka'hurst.hauberk to Verrys", any_args).once
    end

    # #8306: lich-5's DRCM walks to the teller before it withdraws, so a failed
    # withdrawal leaves the character at the bank, and the next item went to a
    # repairer who was not there.
    it "walks back to the repairer when the bank can't cover it, for the rest of the gear" do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCT).to have_received(:walk_to).with(19_073)
    end

    it "stops when the bank can't cover it and it cannot walk back to the repairer" do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)
      allow(DRCT).to receive(:walk_to).and_return(false)

      expect { repair.repair('Verrys', hauberk) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Could not walk back to Verrys for the rest of your gear. Stopping repair.')
    end

    it 'goes to the bank only once: a second refusal puts the item back' do
      lines = { "give my ka'hurst.hauberk to Verrys" => [quote, quote], 'give Verrys' => [no_coin, no_coin] }
      game_says(lines)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCM).to have_received(:ensure_copper_on_hand).once
      expect(DRC).to have_received(:message).with(/still says there isn't enough coin after the bank trip/)
      expect(equipment_manager).to have_received(:empty_hands)
    end

    it 'does not go to the bank when no price was quoted' do
      game_says("give my ka'hurst.hauberk to Verrys" => ['You will need more coin if I am to be repairing that!'])
      allow(DRCM).to receive(:ensure_copper_on_hand)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCM).not_to have_received(:ensure_copper_on_hand)
      expect(DRC).to have_received(:message).with(/quoted no price/)
      expect(equipment_manager).to have_received(:empty_hands)
    end

    it 'does not go to the bank in a town with no bank' do
      repair.instance_variable_set(:@hometown_data, {})
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand)

      expect(repair.repair('Verrys', hauberk)).to be true
      expect(DRCM).not_to have_received(:ensure_copper_on_hand)
      expect(DRC).to have_received(:message).with(/no bank listed/)
    end

    # #8306: returning the put-away's result let the run carry on away from the
    # shop: the next item was given to no one, and the timer reset.
    it 'puts the item back and stops when it cannot walk back to the repairer' do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      allow(DRCT).to receive(:walk_to).and_return(false)

      expect { repair.repair('Verrys', hauberk) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with("Could not walk back to Verrys to repair your ka'hurst.hauberk. Stopping repair.")
      expect(equipment_manager).to have_received(:empty_hands)
      expect(DRC).to have_received(:bput).with("give my ka'hurst.hauberk to Verrys", any_args).once
    end

    it 'names what is still in hand when it cannot walk back and cannot put the item away' do
      game_says("give my ka'hurst.hauberk to Verrys" => [quote], 'give Verrys' => [no_coin])
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      allow(DRCT).to receive(:walk_to).and_return(false)
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      expect { repair.repair('Verrys', hauberk) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with("Could not walk back to Verrys to repair your ka'hurst.hauberk. Could not put away ka'hurst hauberk. Stopping repair.")
    end

    # Catrox, Crossing's metal and leather repairer, quotes in the wording most
    # repairers use, and refuses for coin in the other wording (Evro,
    # 2026-12-09 23:50:38, the same hauberk).
    context 'at Catrox' do
      let(:catrox_quote) do
        %(Catrox looks over the hauberk and says, "That will cost 243909 Kronars to repair.  ) +
          %(Just give it to me again if you want, and I'll have it ready in 10 roisaen.")
      end
      let(:catrox_no_coin) { %(Catrox mutters, "You will need more coin if I am to be repairing that!") }
      let(:catrox_ticket) do
        %(You hand Catrox 243909 Kronars and he gives you back a repair ticket.  Catrox says, ) +
          %("I will complete this work for you in about 10 roisaen.  Please don't lose this ticket!  You must have it to reclaim your hauberk.")
      end

      it 'reads the price from his quote, fetches it and hands the item in again' do
        lines = { "give my ka'hurst.hauberk to Catrox" => [catrox_quote, catrox_quote], 'give Catrox' => [catrox_no_coin, catrox_ticket] }
        game_says(lines)
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)

        expect(repair.repair('Catrox', hauberk)).to be true
        expect(DRCM).to have_received(:ensure_copper_on_hand).with(243_909, settings).once
        expect(DRCT).to have_received(:walk_to).with(19_073)
        expect(DRCI).to have_received(:stow_item?).with('ticket')
        expect(DRC).not_to have_received(:message).with(/quoted no price/)
      end

      # Room speech arriving ahead of Catrox's own replies: a fake quote, then
      # a fake refusal. The price must not come from speech.
      it 'does not take a price from room speech' do
        speech_quote = %(Bob says, "That will cost 9999999 Kronars to repair.  Just give it to me again if you want, and I'll have it ready in 1 roisaen.")
        speech_no_coin = %(Bob says, "You will need more coin if I am to be repairing that!")
        game_says("give my ka'hurst.hauberk to Catrox" => [speech_quote], 'give Catrox' => [speech_no_coin])
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)

        expect(repair.repair('Catrox', hauberk)).to be true
        expect(DRCM).not_to have_received(:ensure_copper_on_hand)
        expect(DRC).to have_received(:message).with(/quoted no price/)
        expect(equipment_manager).to have_received(:empty_hands)
      end

      it 'reads a price written with commas' do
        quote = catrox_quote.sub('243909', '243,909')
        game_says("give my ka'hurst.hauberk to Catrox" => [quote], 'give Catrox' => [catrox_no_coin])
        allow(DRCM).to receive(:ensure_copper_on_hand).and_return(false)

        repair.repair('Catrox', hauberk)
        expect(DRCM).to have_received(:ensure_copper_on_hand).with(243_909, settings)
      end
    end
  end

  describe '#repair_at' do
    it 'stops handing in items after the first one that cannot be put away' do
      responses['give my mortar to Granzer'] = "I will not repair something that isn't broken"
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      $right_hand = 'marble mortar'

      expect(repair.repair_at('Granzer', 2_102_051, [mortar, bowl])).to be false
      expect(equipment_manager).not_to have_received(:get_item?).with(bowl)
    end

    it 'keeps going when the hands are empty although the put-away reported failure' do
      responses['give my mortar to Granzer'] = "I will not repair something that isn't broken"
      responses['give my bowl to Granzer'] = "I will not repair something that isn't broken"
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      expect(repair.repair_at('Granzer', 2_102_051, [mortar, bowl])).to be true
      expect(equipment_manager).to have_received(:get_item?).with(bowl)
    end

    it 'succeeds when there is nothing to repair' do
      expect(repair.repair_at('Granzer', 2_102_051, [])).to be true
    end
  end

  describe '#repair_handler' do
    let(:settings) { OpenStruct.new }
    let(:ragge) { { 'name' => 'Ragge', 'id' => 2_102_052 } }
    let(:last_repair) { Time.at(0) }

    # repair_at leaving an item in hand, the way a failed put-away does.
    def stuck_in_hand(item)
      $right_hand = item
      false
    end

    before do
      allow(repair).to receive(:repair_prep).and_return({ granzer => [mortar], ragge => [bowl] })
      allow(DRCM).to receive(:deposit_coins)
      UserVars.repair_timer_snap = last_repair
    end

    it 'stops before banking or walking when its hands cannot be emptied at the start' do
      $right_hand = 'marble mortar'

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(repair).not_to have_received(:repair_prep)
      expect(DRCT).not_to have_received(:walk_to)
      expect(DRC).to have_received(:message).with(/Could not put away marble mortar before repairing/)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'collects the tickets already out, then stops without banking, once an item is stuck in hand' do
      allow(repair).to receive(:repair_at) { stuck_in_hand('marble mortar') }
      allow(repair).to receive(:tickets_left?).and_return(false)

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(DRCM).not_to have_received(:deposit_coins)
      expect(repair).to have_received(:tickets_left?).with(ragge).ordered
      expect(repair).to have_received(:tickets_left?).with(granzer).ordered
      expect(DRC).to have_received(:message).with(/Could not put away marble mortar/)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'stops at the second repairer when only its item is stuck, after collecting the tickets' do
      allow(repair).to receive(:repair_at).with('Granzer', 2_102_051, [mortar]).and_return(true)
      allow(repair).to receive(:repair_at).with('Ragge', 2_102_052, [bowl]) { stuck_in_hand('deep bowl') }
      allow(repair).to receive(:tickets_left?).and_return(false)

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(repair).to have_received(:repair_at).with('Granzer', 2_102_051, [mortar])
      expect(repair).to have_received(:tickets_left?).with(granzer)
      expect(DRC).to have_received(:message).with(/Could not put away deep bowl/)
    end

    # Kythkani, 2026-11-23 03:24: the pestle came back from Catrox and would not go in the
    # full pack, and the run stopped with the mortar's ticket never handed in.
    it 'hands in the other tickets with the stuck item in one hand, and names what is still in hand' do
      allow(repair).to receive(:repair_prep).and_return({ granzer => [mortar] })
      # The mortar went in for repair from the duffel bag; then the pestle stuck in hand.
      allow(repair).to receive(:repair_at) do
        repair.instance_variable_get(:@origins)['mortar'] = 'duffel bag'
        stuck_in_hand('grooved pestle')
      end
      tickets = 1
      allow(DRC).to receive(:bput) do |command, *_matches|
        case command
        when 'get my Granzer ticket'
          next 'What were you referring' if tickets.zero?

          $left_hand = 'Granzer ticket'
          'You get'
        when 'give my ticket to Granzer'
          tickets -= 1
          $left_hand = 'stone mortar'
          'takes your ticket'
        else
          ''
        end
      end
      # The full pack takes neither; the mortar goes back where it was got from.
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      allow(DRCI).to receive(:put_away_item?) do |noun, container|
        next false unless noun == 'mortar' && container == 'duffel bag'

        $left_hand = nil
        true
      end

      expect { repair.repair_handler('Crossing', settings) }.to raise_error(SystemExit)
      expect(tickets).to eq(0)
      expect($left_hand).to be_nil
      expect(DRC).to have_received(:message).with('Could not put away grooved pestle. Stopping repair.')
      expect(DRC).not_to have_received(:message).with(/Still carrying/)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    it 'adds its flag for where items come from, and deletes it even when it stops' do
      allow(repair).to receive(:repair_at) { stuck_in_hand('marble mortar') }
      allow(repair).to receive(:tickets_left?).and_return(false)

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(Flags.matchers).not_to have_key(CrossingRepair::GOT_FROM_FLAG)
      expect(Flags.flags).not_to have_key(CrossingRepair::GOT_FROM_FLAG)
    end

    it 'does not reset the repair timer when tickets cannot be collected' do
      allow(repair).to receive(:repair_at) do
        $left_hand = 'deep bowl'
        stuck_in_hand('marble mortar') || true
      end
      responses['get my Ragge ticket'] = 'You need a free hand'

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(UserVars.repair_timer_snap).to eq(last_repair)
      expect(DRC).not_to have_received(:bput).with('get my Granzer ticket', any_args)
    end

    it 'collects every ticket from both repairers and resets the repair timer' do
      allow(repair).to receive(:repair_at).and_return(true)
      tickets = { 'Granzer' => 1, 'Ragge' => 2 }
      allow(DRC).to receive(:bput) do |command, *_matches|
        name = command[/^get my (\w+) ticket$/, 1]
        if name
          tickets[name].positive? ? 'You get' : 'What were you referring'
        elsif (name = command[/^give my ticket to (\w+)$/, 1])
          tickets[name] -= 1
          'takes your ticket'
        else
          ''
        end
      end

      expect { repair.repair_handler('Shard', settings) }.not_to raise_error
      expect(tickets).to eq({ 'Granzer' => 0, 'Ragge' => 0 })
      expect(UserVars.repair_timer_snap).not_to eq(last_repair)
    end

    # A failed walk used to skip that repairer's items without a word; the run then
    # deposited, collected and reset the repair timer as if it had repaired.
    context 'when it cannot walk to a repairer' do
      before do
        allow(DRCT).to receive(:walk_to).with(2_102_051).and_return(false)
        responses['get my Granzer ticket'] = 'What were you referring'
        responses['get my Ragge ticket'] = 'What were you referring'
      end

      it 'stops, naming the repairer and every item not handed in' do
        expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
        expect(DRC).to have_received(:message).with('Could not walk to Granzer (room 2102051); not handed in: mortar, bowl. Stopping repair.')
        expect(DRC).not_to have_received(:bput).with('give my bowl to Ragge', any_args)
      end

      it 'collects the tickets already out at the repairers it can reach before it stops' do
        expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
        expect(DRC).to have_received(:bput).with('get my Ragge ticket', any_args)
        expect(DRC).not_to have_received(:bput).with('get my Granzer ticket', any_args)
      end

      # Review of #8284: a Granzer ticket left from an earlier stopped run was
      # handed to a Granzer who is not there, and that stop hid the walk message.
      it 'gives no ticket to the repairer it could not reach, and still says the walk failed' do
        responses['get my Granzer ticket'] = 'You get'

        expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
        expect(DRC).not_to have_received(:bput).with('give my ticket to Granzer', any_args)
        expect(DRC).to have_received(:message).with('Could not walk to Granzer (room 2102051); not handed in: mortar, bowl. Stopping repair.')
      end

      it 'keeps the repair timer and the coin on hand, so the next run tries again' do
        expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
        expect(UserVars.repair_timer_snap).to eq(last_repair)
        expect(DRCM).not_to have_received(:deposit_coins)
        expect(DRC).to have_received(:message).with(/run ;crossing-repair force/)
      end
    end

    it 'keeps the repair timer when a ticket is still not ready after 20 minutes' do
      allow(repair).to receive(:repair_prep).and_return({ granzer => [mortar] })
      allow(repair).to receive(:repair_at).and_return(true)
      allow(repair).to receive(:pause)
      responses['get my Granzer ticket'] = 'You get'
      responses['give my ticket to Granzer'] = "That's not ready yet"

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Your Granzer ticket was still not ready after 20 minutes. Stopping repair.')
      expect(UserVars.repair_timer_snap).to eq(last_repair)
    end

    # Review of #8304 (mrhoribu): a stop whose ticket collection stopped too
    # printed only the second problem, so what first went wrong was lost.
    it 'names the first problem too when collecting the tickets after it stops as well' do
      allow(repair).to receive(:repair_prep).and_return({ granzer => [mortar] })
      allow(repair).to receive(:repair_at) { stuck_in_hand('marble mortar') }
      allow(repair).to receive(:pause)
      responses['get my Granzer ticket'] = 'You get'
      responses['give my ticket to Granzer'] = "That's not ready yet"

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message)
        .with('Could not put away marble mortar. Your Granzer ticket was still not ready after 20 minutes. Stopping repair.')
      expect(DRC).not_to have_received(:message).with('Could not put away marble mortar. Stopping repair.')
    end

    it 'names the town in the rerun command when one was given' do
      repair.instance_variable_set(:@town_arg, 'river')
      allow(repair).to receive(:repair_at) { stuck_in_hand('marble mortar') }

      expect { repair.repair_handler('Riverhaven', settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/;crossing-repair river force/)
    end

    it 'leaves the town out of the rerun command when none was given' do
      allow(repair).to receive(:repair_at) { stuck_in_hand('marble mortar') }

      expect { repair.repair_handler('Shard', settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/;crossing-repair force/)
    end
  end

  describe '#repair_prep' do
    let(:settings) { OpenStruct.new(hometown: 'Throne City') }

    before do
      allow(equipment_manager).to receive(:items).and_return([])
      repair.instance_variable_set(:@repair_withdrawal_amount, 10_000)
      repair.instance_variable_set(:@skip_bank, false)
      allow(DRCM).to receive(:wealth).and_return(0)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
    end

    # Throne City, Raven's Point, Ain Ghazal, Dirge, Knife Clan and Chyolvea have a
    # bank and no repairer in base-town.yaml: the run used to withdraw first.
    it 'stops before the bank in a town with a bank but no repairer' do
      repair.instance_variable_set(:@hometown_data, { 'currency' => 'Lirums', 'deposit' => { 'id' => 1 } })

      expect { repair.repair_prep('Throne City', settings) }.to raise_error(SystemExit)
      expect(DRCM).not_to have_received(:ensure_copper_on_hand)
      expect(DRC).to have_received(:message).with('No repairers found for Throne City in base-town.yaml. Please choose a different town.')
    end

    it 'names the hometown when no town was given' do
      repair.instance_variable_set(:@hometown_data, { 'currency' => 'Lirums', 'deposit' => { 'id' => 1 } })

      expect { repair.repair_prep(nil, settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/No repairers found for Throne City in/)
    end

    it 'says there is no repairer, not no bank, in a town with neither' do
      repair.instance_variable_set(:@hometown_data, { 'currency' => 'Kronars' })

      expect { repair.repair_prep('Arthe Dale', settings) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/No repairers found for Arthe Dale/)
      expect(DRC).not_to have_received(:message).with(/No bank specified/)
    end

    it 'withdraws the repair money in a town with a repairer' do
      repair.instance_variable_set(:@hometown_data, { 'currency' => 'Kronars', 'deposit' => { 'id' => 1 }, 'metal_repair' => granzer })

      expect(repair.repair_prep('Steelclaw Clan', settings)).to eq({ granzer => [] })
      expect(DRCM).to have_received(:ensure_copper_on_hand).with(10_000, settings)
    end
  end

  # Every repairer repairs every item: one repairer per run, the town's first
  # in base-town.yaml's repairers list or the one town_repairer picks.
  describe '#repair_prep: the repairer' do
    let(:dagul) { { 'id' => 12_218, 'name' => 'Dagul' } }
    let(:kamze) { { 'id' => 12_209, 'name' => 'Kamze' } }
    let(:hauberk) { OpenStruct.new(name: 'hauberk', short_name: 'hauberk', leather: false, skip_repair: false) }
    let(:jerkin) { OpenStruct.new(name: 'jerkin', short_name: 'jerkin', leather: true, skip_repair: false) }
    let(:shield) { OpenStruct.new(name: 'shield', short_name: 'shield', leather: false, skip_repair: true) }

    before do
      allow(equipment_manager).to receive(:items).and_return([hauberk, jerkin, shield])
      repair.instance_variable_set(:@repair_withdrawal_amount, 10_000)
      repair.instance_variable_set(:@skip_bank, false)
      allow(DRCM).to receive(:wealth).and_return(0)
      allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
      $test_data = OpenStruct.new(town: { 'Therenborough' => { 'repairers' => [dagul, kamze] } })
    end

    def prep(town_repairer: nil, data: { 'repairers' => [dagul, kamze] })
      repair.instance_variable_set(:@hometown_data, { 'currency' => 'Lirums', 'deposit' => { 'id' => 1 } }.merge(data))
      repair.repair_prep('Therenborough', OpenStruct.new(hometown: 'Therenborough', town_repairer: town_repairer))
    end

    it "sends every item, leather-flagged or not, to the town's first repairer" do
      expect(prep).to eq({ dagul => [hauberk, jerkin] })
    end

    it 'sends them to the repairer town_repairer names' do
      expect(prep(town_repairer: 'kamze')).to eq({ kamze => [hauberk, jerkin] })
    end

    it 'names a town_repairer that is no repairer anywhere and uses the first' do
      expect(prep(town_repairer: 'Kamzee')).to eq({ dagul => [hauberk, jerkin] })
      expect(DRC).to have_received(:message).with('town_repairer Kamzee is no repairer in base-town.yaml; using Dagul in Therenborough.')
    end

    it 'reads an older data/custom copy: metal_repair first, then leather_repair' do
      expect(prep(data: { 'metal_repair' => dagul, 'leather_repair' => kamze })).to eq({ dagul => [hauberk, jerkin] })
    end

    it 'takes a repairers written as one entry' do
      expect(prep(data: { 'repairers' => kamze })).to eq({ kamze => [hauberk, jerkin] })
    end

    it "uses Kamze in Langenfirth, the shipped data's first repairer there" do
      langenfirth = YAML.load_file(File.expand_path('../data/base-town.yaml', __dir__), aliases: true)['Langenfirth']
      repair.instance_variable_set(:@hometown_data, langenfirth)

      expect(repair.repair_prep('Langenfirth', OpenStruct.new(hometown: 'Langenfirth')).keys.map { |r| r['name'] }).to eq(['Kamze'])
    end
  end

  describe '#tickets_left?' do
    it 'stops, naming the repairer, when the walk to it fails with a ticket in hand' do
      responses['get my Granzer ticket'] = 'You get'
      allow(DRCT).to receive(:walk_to).and_return(false)

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).not_to have_received(:bput).with('give my ticket to Granzer', any_args)
      expect(DRC).to have_received(:message).with('Could not walk to Granzer (room 2102051) to hand in your Granzer ticket. Stopping repair.')
    end

    it 'stops the run when there is no free hand to pick up a ticket' do
      responses['get my Granzer ticket'] = 'You need a free hand'
      $right_hand = 'marble mortar'
      $left_hand = 'deep bowl'

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRCT).not_to have_received(:walk_to)
      expect(DRC).to have_received(:message).with(/holding marble mortar and deep bowl/)
    end

    it 'stops the run, saying so, when getting a ticket gets no response' do
      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRCT).not_to have_received(:walk_to)
      expect(DRC).to have_received(:message).with(/No response getting your Granzer ticket/)
    end

    it 'blames the repairer, not the hands, when the ticket is not taken' do
      responses['get my Granzer ticket'] = 'You get'
      $right_hand = 'Granzer ticket'

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/Could not hand in your Granzer ticket \(holding Granzer ticket\)/)
      expect(DRC).not_to have_received(:message).with(/Could not put away/)
      expect(equipment_manager).not_to have_received(:empty_hands)
    end

    # The ticket goes into a free hand and the item comes back in its place.
    def ticket_brings_back(item)
      allow(DRC).to receive(:bput) do |command, *_matches|
        case command
        when 'get my Granzer ticket' then 'You get'
        when 'give my ticket to Granzer'
          $right_hand ? ($left_hand = item) : ($right_hand = item)
          'takes your ticket'
        else ''
        end
      end
    end

    it 'stops the run when the returned item cannot be put away' do
      ticket_brings_back('marble mortar')
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/Could not put away marble mortar/)
    end

    it 'puts the returned item back where it was got from when the gear container will not take it' do
      ticket_brings_back('marble mortar')
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      repair.instance_variable_set(:@origins, { 'mortar' => 'duffel bag' })
      allow(DRCI).to receive(:put_away_item?).with('mortar', 'duffel bag') do
        $right_hand = nil
        true
      end

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be true
      expect(DRCI).to have_received(:put_away_item?).with('mortar', 'duffel bag')
    end

    it 'keeps going with an item already stuck in the other hand once the returned item is put away' do
      $right_hand = 'grooved pestle'
      ticket_brings_back('marble mortar')
      # empty_hands fails on the pestle but puts the mortar away.
      allow(equipment_manager).to receive(:empty_hands) do
        $left_hand = nil
        false
      end

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be true
    end

    it 'stops, naming both, when the returned item stays in hand next to a stuck one' do
      $right_hand = 'grooved pestle'
      ticket_brings_back('marble mortar')
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/Could not put away grooved pestle and marble mortar/)
    end

    it 'gets a ticket with an item stuck in one hand' do
      $right_hand = 'grooved pestle'
      responses['get my Granzer ticket'] = 'What were you referring'

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be false
    end

    it 'keeps going when the returned item is put away although the stow reported failure' do
      responses['get my Granzer ticket'] = 'You get'
      responses['give my ticket to Granzer'] = 'takes your ticket'
      allow(equipment_manager).to receive(:empty_hands).and_return(false)

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be true
    end

    it 'says "an item" rather than nothing when the hands read empty' do
      responses['get my Granzer ticket'] = 'You need a free hand'

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/No free hand to get your Granzer ticket \(holding an item\)/)
    end

    it 'keeps going after a ticket is redeemed and the item put away' do
      responses['get my Granzer ticket'] = 'You get'
      responses['give my ticket to Granzer'] = 'takes your ticket'

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be true
      expect(DRCT).to have_received(:walk_to).with(2_102_051)
    end

    # lich-5 lists "I could not find what you were referring to." among GET's
    # not-found replies (common-crafting.rb CONSUMABLE_GET_COULD_NOT_FIND); not
    # seen in a log as the reply to this GET.
    it "is done, quietly, when GET says it could not find a ticket" do
      game_says('get my Granzer ticket' => 'I could not find what you were referring to.')

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be false
      expect(DRC).not_to have_received(:message)
    end

    it "does not take room speech for GET's 'could not find' reply" do
      game_says('get my Granzer ticket' => 'Bob says, "I could not find what you were referring to."')

      expect { repair.tickets_left?(granzer) }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/No response getting your Granzer ticket/)
    end

    it 'is done, quietly, when there are no tickets left' do
      responses['get my Granzer ticket'] = 'What were you referring'

      result = nil
      expect { result = repair.tickets_left?(granzer) }.not_to raise_error
      expect(result).to be false
      expect(DRC).not_to have_received(:message)
    end
  end

  describe 'where an item was got from' do
    before { repair.instance_variable_set(:@origins, {}) }

    it 'reads the container from the game line (Kythkani, 2026-11-23)' do
      line = 'You get a polished belzune stone mortar from inside your duffel bag.'
      expect(line[CrossingRepair::GOT_FROM, :container]).to eq('duffel bag')
    end

    it 'reads it when the line still carries object links' do
      line = %(You get <a exist="1" noun="mortar">a polished belzune stone mortar</a> from inside your <a exist="2" noun="bag">duffel bag</a>.)
      expect(line[CrossingRepair::GOT_FROM, :container]).to eq('duffel bag')
    end

    it 'reads a container with an apostrophe' do
      line = "You get a loimic grooved pestle from inside your traveler's pack."
      expect(line[CrossingRepair::GOT_FROM, :container]).to eq("traveler's pack")
    end

    it 'reads it when the line starts with a tag' do
      line = '<pushBold/>You get a polished belzune stone mortar from inside your duffel bag.'
      expect(line[CrossingRepair::GOT_FROM, :container]).to eq('duffel bag')
    end

    # Room speech used to match anywhere in the line and could choose where an item went back.
    it 'does not take a get quoted in room speech' do
      expect('Bob says, "You get a mortar from inside your duffel bag."').not_to match(CrossingRepair::GOT_FROM)
    end

    it 'does not take a line that is not a get from a container' do
      expect('You get the feeling you are being watched.').not_to match(CrossingRepair::GOT_FROM)
      expect('Tejat gets a grey stone mortar from inside his watersilk knapsack.').not_to match(CrossingRepair::GOT_FROM)
    end

    it 'notes the container the get came from' do
      Flags[CrossingRepair::GOT_FROM_FLAG] = 'You get a stick from inside your duffel bag.'.match(CrossingRepair::GOT_FROM)
      repair.note_origin('stick')
      expect(repair.instance_variable_get(:@origins)).to eq({ 'stick' => 'duffel bag' })
    end

    it 'notes nothing when the get said nothing about a container' do
      Flags[CrossingRepair::GOT_FROM_FLAG] = false
      repair.note_origin('stick')
      expect(repair.instance_variable_get(:@origins)).to eq({})
    end

    # Kythkani, 2026-11-23: every pass after 03:24 got the mixing stick from the duffel bag,
    # heard "There isn't a scratch on that", could not put it in the full pack and stopped.
    it 'puts an undamaged item back where it was got from when the gear container will not take it' do
      stick = OpenStruct.new(short_name: 'mixing.stick', name: 'stick')
      allow(equipment_manager).to receive(:get_item?) do
        Flags[CrossingRepair::GOT_FROM_FLAG] = 'You get a grooved agonite mixing stick from inside your duffel bag.'.match(CrossingRepair::GOT_FROM)
        true
      end
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      responses['give my mixing.stick to Catrox'] = "There isn't a scratch on that"

      expect(repair.repair('Catrox', stick)).to be true
      expect(DRCI).to have_received(:put_away_item?).with('stick', 'duffel bag')
    end

    it 'does not guess a container when it does not know where the item came from' do
      stick = OpenStruct.new(short_name: 'mixing.stick', name: 'stick')
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      allow(DRCI).to receive(:put_away_item?)
      responses['give my mixing.stick to Catrox'] = "There isn't a scratch on that"

      expect(repair.repair('Catrox', stick)).to be false
      expect(DRCI).not_to have_received(:put_away_item?)
    end

    it 'forgets an earlier container when the next get said nothing' do
      Flags[CrossingRepair::GOT_FROM_FLAG] = 'You get a steel sword from inside your duffel bag.'.match(CrossingRepair::GOT_FROM)
      repair.note_origin('sword')
      Flags[CrossingRepair::GOT_FROM_FLAG] = false
      repair.note_origin('sword')
      expect(repair.instance_variable_get(:@origins)).to eq({})
    end

    # Review of #8146: two gear items share the noun; only the first get named a container.
    it 'does not put a same-noun item got from a belt into the container the first one came from' do
      steel = OpenStruct.new(short_name: 'steel.sword', name: 'sword')
      iron = OpenStruct.new(short_name: 'iron.sword', name: 'sword')
      gets = ['You get a steel sword from inside your duffel bag.'.match(CrossingRepair::GOT_FROM), false]
      allow(equipment_manager).to receive(:get_item?) do
        Flags[CrossingRepair::GOT_FROM_FLAG] = gets.shift
        true
      end
      allow(equipment_manager).to receive(:empty_hands).and_return(false)
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      responses['give my steel.sword to Catrox'] = "There isn't a scratch on that"
      responses['give my iron.sword to Catrox'] = "There isn't a scratch on that"

      expect(repair.repair('Catrox', steel)).to be true
      expect(repair.repair('Catrox', iron)).to be false
      expect(DRCI).to have_received(:put_away_item?).with('sword', 'duffel bag').once
    end

    it 'leaves an item the gear container takes where the settings keep it' do
      stick = OpenStruct.new(short_name: 'mixing.stick', name: 'stick')
      repair.instance_variable_set(:@origins, { 'stick' => 'duffel bag' })
      allow(DRCI).to receive(:put_away_item?)
      responses['give my mixing.stick to Catrox'] = "There isn't a scratch on that"

      expect(repair.repair('Catrox', stick)).to be true
      expect(DRCI).not_to have_received(:put_away_item?)
    end
  end

  describe '#stop_repair' do
    let(:catrox) { { 'name' => 'Catrox', 'id' => 19_093 } }

    it 'names each ticket still carried and what it is for' do
      repair.instance_variable_set(:@repairers, [catrox])
      responses['look at my first Catrox ticket'] = 'Looking at the Catrox ticket you see it is for a polished belzune stone mortar.  You recall that your mortar should be ready by now.'
      responses['look at my second Catrox ticket'] = 'Looking at the Catrox ticket you see it is for a loimic grooved pestle.  You recall that your pestle should be ready any moment now.'
      responses['look at my third Catrox ticket'] = 'I could not find what you were referring to.'

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Still carrying Catrox ticket for polished belzune stone mortar; Catrox ticket for loimic grooved pestle.')
    end

    it 'says nothing about tickets when none is carried' do
      repair.instance_variable_set(:@repairers, [catrox])
      responses['look at my first Catrox ticket'] = 'What were you referring to?'

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).not_to have_received(:message).with(/Still carrying/)
    end

    it 'says there may be more tickets past the last ordinal it looks at' do
      repair.instance_variable_set(:@repairers, [catrox])
      CrossingRepair::TICKET_ORDINALS.each do |ordinal|
        responses["look at my #{ordinal} Catrox ticket"] = 'Looking at the Catrox ticket you see it is for a loimic slender awl.  You recall that your awl should be ready by now.'
      end

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with(/(Catrox ticket for loimic slender awl; ){10}possibly more Catrox tickets\./)
    end

    # The re-run used to drop the settings-file words, and so ran on another profile's settings.
    it 'keeps the town and settings-file words in the re-run command' do
      repair.instance_variable_set(:@town_arg, 'crossing')
      repair.instance_variable_set(:@settings_files, ['task'])

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Once that is sorted out, run ;crossing-repair crossing task force to finish repairing and collect any tickets.')
    end

    # #8307: Lich passes a quoted "Leth Deriel" as one word; printed bare, it
    # came back as two, and "deriel" stopped the re-run as no settings file.
    it 'quotes a town of two words in the re-run command, so it comes back as one word' do
      repair.instance_variable_set(:@town_arg, 'leth deriel')
      repair.instance_variable_set(:@settings_files, ['task'])

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Once that is sorted out, run ;crossing-repair "leth deriel" task force to finish repairing and collect any tickets.')
      expect(ArgParserModel.script_vars('"leth deriel" task force').drop(1)).to eq(['leth deriel', 'task', 'force'])
    end

    it 'looks at no tickets before the repairers are known' do
      expect { repair.stop_repair('Could not put away grooved pestle before repairing.') }.to raise_error(SystemExit)
      expect(DRC).not_to have_received(:bput)
    end

    it 'stops looking when a look gets no answer' do
      repair.instance_variable_set(:@repairers, [catrox])

      expect { repair.stop_repair('Could not put away grooved pestle.') }.to raise_error(SystemExit)
      expect(DRC).to have_received(:bput).with('look at my first Catrox ticket', any_args).once
      expect(DRC).not_to have_received(:bput).with('look at my second Catrox ticket', any_args)
    end
  end

  describe '#should_repair_by_heuristic?' do
    before do
      repair.instance_variable_set(:@repair_heuristic_threshold, 2)
      repair.instance_variable_set(:@repair_heuristic_gear, %w[shield gloves])
    end

    # Outside Lich an unreadable appraisal crashed (nil[:condition]). Inside Lich the
    # nil patch (nil[...] is nil, nil + 1 is 1) made it condition 1, the worst, without
    # a word: that outcome is kept, and now named.
    it 'names an item it cannot appraise and counts it as the worst condition' do
      responses['appraise my shield quick'] = 'Appraise what'

      expect(repair.should_repair_by_heuristic?).to be true
      expect(DRC).to have_received(:message).with('Could not read the condition of your shield from APPRAISE; counting it as battered and practically destroyed.')
    end

    it 'treats an appraisal that gets no reply the same way' do
      expect(repair.should_repair_by_heuristic?).to be true
      expect(DRC).to have_received(:message).with(/Could not read the condition of your shield/)
    end

    it 'does not repair for an unreadable item with a threshold of 0, and goes on to the next item' do
      repair.instance_variable_set(:@repair_heuristic_threshold, 0)
      responses['appraise my shield quick'] = 'I could not find'
      responses['appraise my gloves quick'] = 'You think the gloves are worth about 50 kronars and is badly damaged'

      expect(repair.should_repair_by_heuristic?).to be false
      expect(DRC).to have_received(:bput).with('appraise my gloves quick', any_args)
    end

    it 'says nothing about an item it can read' do
      responses['appraise my shield quick'] = 'You think the shield is worth about 50 kronars and is in good condition'
      responses['appraise my gloves quick'] = 'You think the gloves are worth about 50 kronars and is in pristine condition'

      expect(repair.should_repair_by_heuristic?).to be false
      expect(DRC).not_to have_received(:message)
    end
  end

  describe '#turn_in_ticket' do
    before do
      allow(repair).to receive(:fput)
      allow(repair).to receive(:pause)
    end

    it 'is taken when the repairer takes the ticket' do
      responses['give my ticket to Granzer'] = 'takes your ticket'

      expect(repair.turn_in_ticket('Granzer')).to be true
    end

    it 'gives again without naming the ticket when asked to' do
      responses['give my ticket to Granzer'] = "You don't need to specify the object"
      responses['give Granzer'] = 'You hand'
      $right_hand = 'Granzer ticket'

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair).not_to have_received(:fput)
    end

    it 'swaps the ticket to the right hand before giving again' do
      responses['give my ticket to Granzer'] = "You don't need to specify the object"
      responses['give Granzer'] = 'You hand'
      $left_hand = 'Granzer ticket'

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair).to have_received(:fput).with('swap')
    end

    # Review of #8146: with an item stuck in the right hand the ticket is got into the
    # left; a bare GIVE would offer the stuck item instead of the ticket.
    it 'swaps the ticket to the right hand before giving again when the right hand holds a stuck item' do
      $right_hand = 'grooved pestle'
      $left_hand = 'Granzer ticket'
      responses['give my ticket to Granzer'] = "You don't need to specify the object"
      allow(DRC).to receive(:bput).with('give Granzer', any_args) do
        $right_hand == 'Granzer ticket' ? 'You hand' : "There isn't a scratch on that"
      end
      allow(repair).to receive(:fput).with('swap') { $right_hand, $left_hand = $left_hand, $right_hand }

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair).to have_received(:fput).with('swap').once
    end

    it 'waits and tries again while the repair is not finished' do
      replies = ['almost done', 'takes your ticket']
      allow(DRC).to receive(:bput).with('give my ticket to Granzer', any_args) { replies.shift }

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair).to have_received(:pause).with(30).once
    end

    it "waits and tries again when Verrys says the repair isn't ready" do
      # The first reply is Verrys's real game line, matched against the script's own
      # match list the way bput does; the retry is then handed in.
      not_ready = %(The Crafty Lady Verrys shakes her head.  "That's not ready yet, sir.  Check your ticket for the estimated time, and please be patient.")
      replies = [->(matches) { matches.find { |match| not_ready =~ /#{match}/i } || '' }, ->(_matches) { 'You hand' }]
      allow(DRC).to receive(:bput).with('give my ticket to Verrys', any_args) { |_command, *matches| replies.shift.call(matches) }

      expect(repair.turn_in_ticket('Verrys')).to be true
      expect(repair).to have_received(:pause).with(30).once
    end

    it 'is not taken when the give gets no response' do
      expect(repair.turn_in_ticket('Granzer')).to be false
    end

    it 'stops, naming the ticket, when it is still not ready after 20 minutes of tries 30 s apart' do
      responses['give my ticket to Granzer'] = "That's not ready yet"

      expect { repair.turn_in_ticket('Granzer') }.to raise_error(SystemExit)
      expect(repair).to have_received(:pause).with(30).exactly(40).times
      expect(DRC).to have_received(:bput).with('give my ticket to Granzer', any_args).exactly(41).times
      expect(DRC).to have_received(:message).with('Your Granzer ticket was still not ready after 20 minutes. Stopping repair.')
    end

    it 'counts the wait for each ticket afresh' do
      replies = (["That's not ready yet"] * 39) + ['takes your ticket'] + (["That's not ready yet"] * 39) + ['takes your ticket']
      allow(DRC).to receive(:bput).with('give my ticket to Granzer', any_args) { replies.shift }

      expect(repair.turn_in_ticket('Granzer')).to be true
      expect(repair.turn_in_ticket('Granzer')).to be true
    end

    it "gives up when the bare give is answered \"You don't need to specify the object\" too" do
      responses['give my ticket to Granzer'] = "You don't need to specify the object"
      responses['give Granzer'] = "You don't need to specify the object"
      $right_hand = 'Granzer ticket'

      expect(repair.turn_in_ticket('Granzer')).to be false
      expect(DRC).to have_received(:bput).with('give Granzer', any_args).once
    end
  end
end

# Words after the town name settings files (args.flex), as in combat-trainer:
# `crossing-repair Crossing task` reads <Character>-task.yaml as well, so a
# profile can carry its own repair_timer.
RSpec.describe 'CrossingRepair settings files named on the command line' do
  # Setup file alone, and setup merged with Testchar-task.yaml, as Lich's
  # get_settings returns them. The harness get_settings ignores its argument,
  # so the stub below answers by file list: a spec passes only if the script
  # asks for the files the command line named.
  let(:setup_timer) { 10_800 }
  let(:task_timer) { 43_200 }
  let(:profiles_dir) { File.join(script_dir, 'profiles') }
  let(:script_dir) { Dir.mktmpdir('crossing-repair-profiles') }

  around do |example|
    saved = $HOMETOWN_REGEX
    $HOMETOWN_REGEX = /^(crossing|riverhaven|shard)$/i
    example.run
  ensure
    $HOMETOWN_REGEX = saved
  end

  before do
    reset_data
    $settings_called_with = nil
    $parse_args_model = true
    stub_const('SCRIPT_DIR', script_dir)
    FileUtils.mkdir_p(profiles_dir)
    File.write(File.join(profiles_dir, 'Testchar-task.yaml'), "repair_timer: #{task_timer}\n")
    allow(DRC).to receive(:message)
    allow_any_instance_of(CrossingRepair).to receive(:repair_handler)
    allow_any_instance_of(CrossingRepair).to receive(:start_script)
    allow_any_instance_of(CrossingRepair).to receive(:get_settings) do |_repair, files|
      $settings_called_with = files
      timer = files == ['task'] ? task_timer : setup_timer
      OpenStruct.new(repair_timer: timer, sell_loot_money_on_hand: '3 silver', hometown: 'Crossing', instrument: 'zills')
    end
    allow(EquipmentManager).to receive(:new).and_return(double('EquipmentManager', wear_equipment_set?: true, empty_hands: true))
    $test_data = OpenStruct.new(town: { 'Crossing' => {} })
    UserVars.repair_timer_snap = Time.now - (4 * 3600)
  end

  after { FileUtils.rm_rf(script_dir) }

  it 'reads the settings files named after the town' do
    $script_vars = ArgParserModel.script_vars('Crossing task')

    expect { CrossingRepair.new }.to raise_error(SystemExit)

    expect($settings_called_with).to eq(['task'])
  end

  it 'still takes the town, force and debug words as arguments, not as settings files' do
    $script_vars = ArgParserModel.script_vars('Crossing force debug task')

    CrossingRepair.new

    expect($settings_called_with).to eq(['task'])
  end

  it 'names the settings files in the re-run command when it stops' do
    allow_any_instance_of(CrossingRepair).to receive(:repair_handler) { |repair, *_args| repair.stop_repair('Could not put away grooved pestle.') }
    $script_vars = ArgParserModel.script_vars('Crossing force task')

    expect { CrossingRepair.new }.to raise_error(SystemExit)
    expect(DRC).to have_received(:message).with('Once that is sorted out, run ;crossing-repair crossing task force to finish repairing and collect any tickets.')
  end

  it 'reads only the setup file when no settings file is named' do
    $script_vars = ArgParserModel.script_vars('Crossing')

    CrossingRepair.new

    expect($settings_called_with).to eq([])
  end

  # Same snap time (4 hours ago) in both: the setup file's 3-hour timer has run
  # out, the task file's 12-hour one has not.
  it "skips the repair while the named file's repair_timer has not run out" do
    $script_vars = ArgParserModel.script_vars('Crossing task')
    expect_any_instance_of(CrossingRepair).not_to receive(:repair_handler)

    expect { CrossingRepair.new }.to raise_error(SystemExit)
    expect($settings_called_with).to eq(['task'])
  end

  it "repairs on the setup file's timer when no settings file is named" do
    $script_vars = ArgParserModel.script_vars('Crossing')

    repair = CrossingRepair.new

    expect(repair).to have_received(:repair_handler)
  end

  it "repairs once the named file's shorter repair_timer has run out" do
    allow_any_instance_of(CrossingRepair).to receive(:get_settings) do |_repair, files|
      $settings_called_with = files
      OpenStruct.new(repair_timer: files == ['task'] ? 3600 : 43_200, sell_loot_money_on_hand: '3 silver', hometown: 'Crossing', instrument: 'zills')
    end
    $script_vars = ArgParserModel.script_vars('Crossing task')

    repair = CrossingRepair.new

    expect(repair).to have_received(:repair_handler)
    expect($settings_called_with).to eq(['task'])
  end

  # The comment above the unrecognized-town check: a player who named a town may
  # be far from home, and a typo must not walk them off to the default town.
  describe 'a word that names no settings file' do
    it 'stops without repairing when the town is mistyped' do
      $script_vars = ArgParserModel.script_vars('Crosing')
      expect_any_instance_of(CrossingRepair).not_to receive(:repair_handler)

      expect { CrossingRepair.new }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Not a town or a settings file: Crosing')
      expect($settings_called_with).to be_nil
    end

    it 'stops when the settings file name is mistyped after a town' do
      $script_vars = ArgParserModel.script_vars('Crossing tsak')

      expect { CrossingRepair.new }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Not a town or a settings file: tsak')
      expect($settings_called_with).to be_nil
    end

    it 'names every unknown word but not the ones that exist' do
      $script_vars = ArgParserModel.script_vars('task foo bar')

      expect { CrossingRepair.new }.to raise_error(SystemExit)
      expect(DRC).to have_received(:message).with('Not a town or a settings file: foo, bar')
    end

    it 'finds the file in the game-instance profile directory Lich uses' do
      instance_dir = File.join(script_dir, 'data', 'DRX')
      FileUtils.mkdir_p(instance_dir)
      File.write(File.join(instance_dir, 'Testchar-hunt.yaml'), "repair_timer: 3600\n")
      stub_const('DATA_DIR', File.join(script_dir, 'data'))
      XMLData.game = 'DRX'
      $script_vars = ArgParserModel.script_vars('Crossing hunt')

      CrossingRepair.new

      expect($settings_called_with).to eq(['hunt'])
    end
  end
end

# force_repair_town and fang_cove_override_town pick the repair town, as the
# town argument does. A value that is not a town, or names a town with no
# repairer, was always dropped without a word and the run repaired in the
# hometown. It still does (default use is unchanged), but now says so, on runs
# that repair.
RSpec.describe 'CrossingRepair town settings' do
  let(:script_dir) { Dir.mktmpdir('crossing-repair-towns') }
  let(:handled) { [] }

  # The towns DRC.get_town_name knows here; Hara'jaal is a base-town.yaml key
  # it does not know (lich-5's $HOMETOWN_REGEX_MAP has no Hara'jaal).
  let(:town_names) { { 'crossing' => 'Crossing', 'cross' => 'Crossing', 'shard' => 'Shard', 'throne city' => 'Throne City' } }

  around do |example|
    saved = $HOMETOWN_REGEX
    $HOMETOWN_REGEX = /^(crossing|cross|shard)$/i
    example.run
  ensure
    $HOMETOWN_REGEX = saved
  end

  before do
    reset_data
    $parse_args_model = true
    stub_const('SCRIPT_DIR', script_dir)
    FileUtils.mkdir_p(File.join(script_dir, 'profiles'))
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:get_town_name) { |text| town_names[text.to_s.downcase] }
    allow_any_instance_of(CrossingRepair).to receive(:start_script)
    allow_any_instance_of(CrossingRepair).to receive(:repair_handler) { |_repair, town, settings| handled << [town, settings.hometown] }
    allow(EquipmentManager).to receive(:new).and_return(double('EquipmentManager', wear_equipment_set?: true, empty_hands: true))
    $test_data = OpenStruct.new(town: {
      'Crossing'    => { 'metal_repair' => { 'id' => 19_093, 'name' => 'Catrox' } },
      'Shard'       => { 'metal_repair' => { 'id' => 19_270, 'name' => 'Ylono' } },
      "Hara'jaal"   => { 'metal_repair' => { 'id' => 15_313, 'name' => 'Ushei' } },
      'Chyolvea'    => {},
      'Throne City' => {}
    })
    UserVars.repair_timer_snap = Time.now - (4 * 3600)
  end

  after { FileUtils.rm_rf(script_dir) }

  def run_with(arguments, **town_settings)
    settings = OpenStruct.new(hometown: 'Shard', repair_timer: 600, sell_loot_money_on_hand: '3 silver', instrument: 'zills', **town_settings)
    allow_any_instance_of(CrossingRepair).to receive(:get_settings).and_return(settings)
    $script_vars = ArgParserModel.script_vars(arguments)
    CrossingRepair.new
  end

  it 'repairs in the hometown, as before, and says so, when force_repair_town is not a town' do
    run_with('', force_repair_town: 'Crosing')

    expect(handled).to eq([[nil, 'Shard']])
    expect(DRC).to have_received(:message).with('force_repair_town Crosing is not a town; repairing in your hometown instead, as before.')
    expect(DRC).to have_received(:message).with("To repair elsewhere, set it to a town's full name: https://elanthipedia.play.net/Category:Cities")
  end

  it 'repairs in the hometown, as before, and says so, when fang_cove_override_town is not a town' do
    run_with('', fang_cove_override_town: 'Crosing')

    expect(handled).to eq([[nil, 'Shard']])
    expect(DRC).to have_received(:message).with('fang_cove_override_town Crosing is not a town; repairing in your hometown instead, as before.')
  end

  it 'repairs in the hometown, as before, and says so, when the setting names a town with no repairer (Chyolvea)' do
    run_with('', fang_cove_override_town: 'Chyolvea')

    expect(handled).to eq([[nil, 'Shard']])
    expect(DRC).to have_received(:message).with('fang_cove_override_town Chyolvea names Chyolvea, which has no repairer in base-town.yaml; repairing in your hometown instead, as before.')
  end

  # Throne City is a town DRC.get_town_name knows, with no repairer. The
  # setting was always used, and repair_prep stopped the run ("No repairers
  # found"); it still is, so that stop (now before any bank trip) stays.
  it 'uses a town DRC.get_town_name knows even when it has no repairer, as before' do
    run_with('', force_repair_town: 'Throne City')

    expect(handled).to eq([['Throne City', 'Throne City']])
    expect(DRC).not_to have_received(:message).with(/hometown instead/)
  end

  it 'says nothing about a bad town setting on a run the timer skips' do
    UserVars.repair_timer_snap = Time.now

    expect { run_with('', force_repair_town: 'Crosing') }.to raise_error(SystemExit)
    expect(handled).to be_empty
    expect(DRC).not_to have_received(:message).with(/is not a town/)
  end

  it 'repairs in the town a short force_repair_town names' do
    run_with('', force_repair_town: 'cross')
    expect(handled).to eq([%w[Crossing Crossing]])
  end

  it "takes a base-town.yaml town that DRC.get_town_name does not know yet (Hara'jaal)" do
    run_with('', force_repair_town: "Hara'jaal")
    expect(handled).to eq([["Hara'jaal", "Hara'jaal"]])
    expect(DRC).not_to have_received(:message).with(/hometown instead/)
  end

  it 'takes such a town whatever the case it is written in' do
    run_with('', force_repair_town: "hara'jaal")
    expect(handled).to eq([["Hara'jaal", "Hara'jaal"]])
  end

  it 'goes to the town argument whatever the town setting says' do
    run_with('shard', force_repair_town: 'Crosing')
    expect(handled).to eq([%w[Shard Shard]])
  end

  it 'reads force_repair_town ahead of fang_cove_override_town, as before' do
    run_with('', force_repair_town: 'Crossing', fang_cove_override_town: 'Crosing')
    expect(handled).to eq([%w[Crossing Crossing]])
  end

  it 'repairs in the hometown when no town setting is given, or it is blank' do
    run_with('', force_repair_town: '  ')
    expect(handled).to eq([[nil, 'Shard']])
    expect(DRC).not_to have_received(:message).with(/Could not identify/)
  end

  # parse_args matched /force/i and /debug/i anywhere in a word, so a settings
  # file with either in its name forced the run (or turned on debug) and was
  # never read.
  describe 'force and debug as whole words only' do
    before do
      %w[workforce nodebug].each { |word| File.write(File.join(script_dir, 'profiles', "Testchar-#{word}.yaml"), "repair_timer: 99999\n") }
      allow_any_instance_of(CrossingRepair).to receive(:get_settings) do |_repair, files|
        $settings_called_with = files
        OpenStruct.new(hometown: 'Crossing', repair_timer: 99_999, sell_loot_money_on_hand: '3 silver', instrument: 'zills')
      end
      UserVars.repair_timer_snap = Time.now # the timer has not run out: only force would repair
      $debug_mode_crossing_repair = nil
    end

    after { $debug_mode_crossing_repair = nil }

    it "reads 'workforce' as a settings file, and does not force the run" do
      $script_vars = ArgParserModel.script_vars('Crossing workforce')

      expect { CrossingRepair.new }.to raise_error(SystemExit)
      expect($settings_called_with).to eq(['workforce'])
      expect(handled).to be_empty
    end

    it "reads 'nodebug' as a settings file, and does not turn on debug" do
      $script_vars = ArgParserModel.script_vars('Crossing nodebug')

      expect { CrossingRepair.new }.to raise_error(SystemExit)
      expect($settings_called_with).to eq(['nodebug'])
      expect($debug_mode_crossing_repair).to be_falsey
    end

    it 'forces the run with force_repair, as the unanchored pattern did' do
      $script_vars = ArgParserModel.script_vars('Crossing force_repair')

      CrossingRepair.new
      expect(handled).not_to be_empty
    end

    it 'still forces the run with force' do
      $script_vars = ArgParserModel.script_vars('Crossing force')

      CrossingRepair.new
      expect(handled).to eq([%w[Crossing Crossing]])
    end
  end
end

# The performance script crossing-repair starts for TDPs while it walks.
RSpec.describe 'CrossingRepair performance script' do
  let(:repair) { CrossingRepair.allocate }
  let(:settings) { OpenStruct.new }
  let(:exit_hooks) { [] }

  before do
    repair.instance_variable_set(:@equipment_manager, double('EquipmentManager', empty_hands: true))
    allow(repair).to receive(:before_dying) { |&hook| exit_hooks << hook }
    allow(repair).to receive(:repair_prep).and_return({})
    allow(DRCM).to receive(:deposit_coins)
    allow(DRC).to receive(:message)
    $right_hand = nil
    $left_hand = nil
  end

  after do
    $right_hand = nil
    $left_hand = nil
  end

  # The script ends (finished, stopped or killed): Lich runs the before_dying hooks.
  def script_ends
    exit_hooks.each(&:call)
  end

  it 'starts it for the repair, and stops it when the run ends' do
    repair.repair_handler('Crossing', settings)
    expect($started_scripts).to eq([['performance', ['noclean']]])

    $running_scripts << 'performance'
    script_ends
    expect($stopped_scripts).to eq(['performance'])
  end

  it 'leaves a performance script running that it did not start' do
    allow(repair).to receive(:start_script).with('performance', ['noclean']).and_return(nil) # already running
    repair.repair_handler('Crossing', settings)

    $running_scripts << 'performance'
    script_ends
    expect($stopped_scripts).to be_empty
  end

  it 'does not start it when something it could not put away is in hand' do
    $right_hand = 'marble mortar'

    expect { repair.repair_handler('Crossing', settings) }.to raise_error(SystemExit)
    expect($started_scripts).to be_empty
  end

  it 'does not start it with an instrument to hold, or at 1750 Performance' do
    repair.repair_handler('Crossing', OpenStruct.new(instrument: 'lyre'))
    allow(DRSkill).to receive(:getrank).with('Performance').and_return(1750)
    repair.repair_handler('Crossing', settings)

    expect($started_scripts).to be_empty
  end

  # The hook used to sit after the class, stopping any performance script at exit.
  it 'adds no hook outside the class that stops a performance script' do
    main = TOPLEVEL_BINDING.receiver
    allow(main).to receive(:before_dying) { |&hook| exit_hooks << hook }
    allow(CrossingRepair).to receive(:new)

    run_lic_entry('crossing-repair.lic', 'CrossingRepair')
    $running_scripts << 'performance'
    script_ends
    expect($stopped_scripts).to be_empty
  end

  it 'is not started before the hands are checked when run from the command line' do
    $parse_args_model = true
    $script_vars = ArgParserModel.script_vars('')
    allow_any_instance_of(CrossingRepair).to receive(:get_settings).and_return(OpenStruct.new(hometown: 'Crossing', sell_loot_money_on_hand: '3 silver'))
    allow_any_instance_of(CrossingRepair).to receive(:should_repair?).and_return(true)
    allow(EquipmentManager).to receive(:new).and_return(double('EquipmentManager', wear_equipment_set?: true, empty_hands: false))
    $test_data = OpenStruct.new(town: { 'Crossing' => {} })
    $right_hand = 'marble mortar'

    expect { CrossingRepair.new }.to raise_error(SystemExit)
    expect($started_scripts).to be_empty
  end
end

# Default use, driven from the command line: training-manager after every
# hunt, by hand with no words or a town, and t2 task profiles.
RSpec.describe 'crossing-repair in default use' do
  it_behaves_like 'the repair default use', CrossingRepair, 'crossing-repair'
end
