# frozen_string_literal: true

load_lic_class('theurgy.lic', 'TheurgyActions')

# The altar devotions judged on the game's own replies (layer 16:
# altar-clean, altar-wave, and the altar KNEEL before KISS).
#
# - CLEAN ALTAR WITH HOLY WATER, theurgy's own command
#   (player log, 2022-03-20): a start line, a
#   10 s roundtime, "You diligently work, ...", another 10 s roundtime,
#   then the closing line. In the game logs (theurgy's and favor.lic's washes):
#   every start is "You begin to wash <altar> with your holy water." and
#   every close "You finish your job, pleased to see that the <word>
#   altar all but sparkles from your gentle care."; spoken copies of both
#   exist, so both are anchored to the start of the line.
# - WAVE INCENSE AT <target>: the user (2026-12-30): "incense waving is
#   the same at a prayer mat as at an altar. the mat is just like a
#   portable altar for devotion purposes." The mat's line (2022-01-04 mat
#   run; player log, 2026-12-29) is the one success at both; the
#   refusal "I do not understand what you mean." (2026-12-29 14:54:29).
# - The bare KNEEL at the altar: "You kneel down upon the ground."
#   (2026-12-29 14:54:32), "You kneel." (sitting, player log,
#   2026-12-09), "Subservient type, eh?  (You are already
#   kneeling.)" (player log, 2026-03-02). KISS kneeling at the altar:
#   "You bend forward to kiss a carved wooden altar, a gesture of your
#   humble devotions to the gods." (player log, 2026-12-30, Shard altar
#   8178, user-approved live capture), the one reply that counts.
RSpec.describe TheurgyActions, 'altar devotions' do
  # DRC.bput picks its reply as lich-5 does: '' when no line matches
  # (the timeout).
  include GameLineFeed

  # Stripped forms of another player's speech, whisper and ESP, as bput
  # and matchtimeout see them.
  def spoken(text)
    [%(Mallory says, "#{text}"), %(Mallory whispers, "#{text}"), %([General][Mallory] "#{text}")]
  end

  let(:actions) do
    described_class.allocate.tap do |a|
      a.instance_variable_set(:@data, { 'altar' => { 'id' => 1 } })
      a.instance_variable_set(:@water_holder, 'chalice')
      a.instance_variable_set(:@theurgy_supply_container, "traveler's pack")
    end
  end

  before do
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:fix_standing)
    allow(actions).to receive(:pause)
    allow(actions).to receive(:waitrt?)
  end

  describe '#clean_altar' do
    # Player log, 2022-03-20, verbatim.
    obsidian_start = 'You begin to wash a black obsidian altar with your holy water.'
    obsidian_job = ['Roundtime: 10 sec.',
                    'You diligently work, getting between the cracks and behind the tight corners of the obsidian altar.',
                    'Roundtime: 10 sec.',
                    'You finish your job, pleased to see that the obsidian altar all but sparkles from your gentle care.']
    # The most common pair in the game logs.
    living_wood_start = 'You begin to wash a living wood altar with your holy water.'
    living_wood_finish = 'You finish your job, pleased to see that the wood altar all but sparkles from your gentle care.'

    let(:waits) { [] }

    before do
      allow(actions).to receive(:holy_water_ready?).and_return(true)
      allow(actions).to receive(:walked_to?).and_return(true)
      allow(actions).to receive(:get_supply).and_return('#80040')
      allow(actions).to receive(:put_supply).and_return(true)
    end

    # CLEAN gets +clean_lines+ (bput reads them in order); the wait after it
    # reads +job_lines+ the way lich-5 matchtimeout does (its strings joined
    # into /x/i, the first line that matches returned, false when none does).
    def clean_with(clean_lines, job_lines = [])
      allow(DRC).to receive(:bput).with('clean altar with holy water', any_args) do |_command, *patterns|
        game_reply(clean_lines, patterns)
      end
      allow(actions).to receive(:matchtimeout) do |seconds, *strings|
        regex = /#{strings.flatten.join('|')}/i
        waits << { seconds: seconds, line: job_lines.find { |line| line =~ regex } || false }
        waits.last[:line]
      end
    end

    it 'counts the obsidian-altar wash: the start line, then the closing line within 90 seconds' do
      clean_with([obsidian_start, 'Roundtime: 10 sec.'], obsidian_job)

      expect(actions.clean_altar).to be(true)

      expect(waits).to eq([{ seconds: 90,
                             line: 'You finish your job, pleased to see that the obsidian altar all but sparkles from your gentle care.' }])
      expect(actions).to have_received(:put_supply).with('#80040')
      expect(DRC).not_to have_received(:message)
    end

    it 'counts the living wood wash' do
      clean_with([living_wood_start], [living_wood_finish])

      expect(actions.clean_altar).to be(true)
    end

    it 'waits past the middle line and the roundtimes for the closing line' do
      clean_with([obsidian_start], obsidian_job.take(3))

      expect(actions.clean_altar).to be(false)

      expect(DRC).to have_received(:message).with("Theurgy: ending the clean_altar ritual: the cleaning didn't finish within 90 seconds.")
    end

    # The old check counted any roundtime as the start.
    it 'does not count a roundtime with no start line, waits for nothing and puts the holder back' do
      clean_with(['Roundtime: 10 sec.'], obsidian_job)

      expect(actions.clean_altar).to be(false)

      expect(waits).to be_empty
      expect(actions).to have_received(:put_supply).with('#80040')
      expect(DRC).to have_received(:message).with('Theurgy: ending the clean_altar ritual: cleaning the altar did not work (no reply theurgy knows).')
    end

    it "does not count another player's spoken start line" do
      clean_with([*spoken(obsidian_start), 'Roundtime: 10 sec.'], obsidian_job)

      expect(actions.clean_altar).to be(false)

      expect(waits).to be_empty
      expect(DRC).to have_received(:message).with('Theurgy: ending the clean_altar ritual: cleaning the altar did not work (no reply theurgy knows).')
    end

    it "does not end the wait on another player's spoken closing line" do
      clean_with([living_wood_start], spoken(living_wood_finish))

      expect(actions.clean_altar).to be(false)

      expect(DRC).to have_received(:message).with("Theurgy: ending the clean_altar ritual: the cleaning didn't finish within 90 seconds.")
    end

    it 'ends the wait on the game line that follows the spoken copies' do
      clean_with([*spoken(obsidian_start), obsidian_start], [*spoken(living_wood_finish), *obsidian_job])

      expect(actions.clean_altar).to be(true)

      expect(waits.map { |wait| wait[:line] }).to eq([obsidian_job.last])
    end
  end

  describe 'waving the incense' do
    # 2022-01-04 mat run, 21:45:35, verbatim.
    mat_wave = 'You wave your burnt incense over a woven dark green pine-needle prayer mat bound together by coarse ' \
               'wolverine-hair yarn.  Wisps of smoke trail down onto the prayer mat, joining together to form a light ' \
               'haze before fading out entirely.'
    # Player log, 2026-12-29, verbatim.
    silk_mat_wave = 'You wave your burnt incense over a shadowy black silk prayer mat painted with the image of a brilliant ' \
                    'silver wolf.  Wisps of smoke trail down onto the prayer mat, joining together to form a light haze ' \
                    'before fading out entirely.'
    # 2026-12-29 14:54:29, verbatim.
    refusal = 'I do not understand what you mean.'

    def wave_reply(target, *lines)
      allow(DRC).to receive(:bput).with("wave incense at #{target}", any_args) do |_command, *patterns|
        game_reply(lines, patterns)
      end
    end

    { 'at the altar'      => [nil, 'altar', 'the altar'],
      'on the prayer mat' => ['prayer tapestry', 'prayer tapestry', 'your prayer tapestry'] }.each do |where, (mat, target, named)|
      context where do
        before { actions.instance_variable_set(:@prayer_mat, mat) }

        it 'counts the wave on its own line' do
          wave_reply(target, mat_wave)

          expect(actions.wave_incense).to be(true)

          expect(DRC).not_to have_received(:message)
        end

        it 'counts the wave over another prayer mat (no altar line is logged)' do
          wave_reply(target, silk_mat_wave)

          expect(actions.wave_incense).to be(true)
        end

        # Not a logged line: no log holds WAVE's altar line, so a wave worded
        # without the mat's " over " still counts.
        it 'counts an incense wave worded without "over"' do
          wave_reply(target, 'You wave your burnt incense before the altar.')

          expect(actions.wave_incense).to be(true)
        end

        it 'does not count "I do not understand what you mean." and says so' do
          wave_reply(target, refusal)

          expect(actions.wave_incense).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: ending the incense ritual: waving the incense at #{named} did not work (the game said \"I do not understand what you mean.\")."
          )
        end

        it 'does not count a wave with no reply theurgy knows and says so' do
          wave_reply(target)

          expect(actions.wave_incense).to be(false)

          expect(DRC).to have_received(:message).with(
            "Theurgy: ending the incense ritual: waving the incense at #{named} did not work (no reply theurgy knows)."
          )
        end

        it "does not count another player's spoken wave line" do
          wave_reply(target, *spoken(mat_wave))

          expect(actions.wave_incense).to be(false)
        end

        # Not a logged line: a WAVE line that waves no incense over anything.
        it 'does not count a wave of something other than incense' do
          wave_reply(target, 'You wave your hand.')

          expect(actions.wave_incense).to be(false)
        end
      end
    end
  end

  describe '#kiss_altar at the altar' do
    before do
      actions.instance_variable_set(:@prayer_mat, nil)
      allow(actions).to receive(:walk_to_altar_or_prayer_mat).and_return(true)
    end

    # KNEEL gets +lines+ back; KISS the devotion line (player log,
    # 2026-12-30, Shard altar 8178), as lich-5's bput reads them.
    def kneel_reply(*lines)
      allow(DRC).to receive(:bput).with('kneel', any_args) { |_command, *patterns| game_reply(lines, patterns) }
      allow(DRC).to receive(:bput).with('kiss altar', any_args) do |_command, *patterns|
        game_reply(['You bend forward to kiss a carved wooden altar, a gesture of your humble devotions to the gods.'], patterns)
      end
    end

    { 'standing'         => 'You kneel down upon the ground.',
      'sitting'          => 'You kneel.',
      'already kneeling' => 'Subservient type, eh?  (You are already kneeling.)' }.each do |posture, line|
      it "kisses the altar once kneeling (#{posture}: \"#{line}\")" do
        kneel_reply(line)

        expect(actions.kiss_altar).to be(true)

        expect(DRC).to have_received(:bput).with('kiss altar', any_args)
        expect(DRC).not_to have_received(:message)
      end
    end

    it 'does not kiss, stands and says why when KNEEL gets no reply theurgy knows' do
      kneel_reply

      expect(actions.kiss_altar).to be(false)

      expect(DRC).not_to have_received(:bput).with('kiss altar', any_args)
      expect(DRC).to have_received(:fix_standing).twice
      expect(DRC).to have_received(:message).with(
        'Theurgy: ending the kiss_altar ritual: kneeling at the altar did not work (no reply theurgy knows).'
      )
    end

    it "does not count another player's spoken kneel line" do
      kneel_reply(*spoken('You kneel down upon the ground.'))

      expect(actions.kiss_altar).to be(false)

      expect(DRC).not_to have_received(:bput).with('kiss altar', any_args)
    end
  end
end
